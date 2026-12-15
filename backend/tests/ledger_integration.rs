use axum::{
    body::{to_bytes, Body},
    http::{header, Method, Request, StatusCode},
    Router,
};
use contabilidad_backend::{
    auth::{generate_access_token, hash_password, UserPublic, UserRole},
    accounts::AccountsBalancesResponse,
    build_router,
    config::Config,
    fx::FxService,
    notifications::{NoopPushNotifier, NotificationService},
    operations::models::{
        OpStatus, OpType, OperationDetailDto, OperationDto, OperationListResponse,
    },
    AppState,
};
use rust_decimal::Decimal;
use serde::de::DeserializeOwned;
use serde_json::{json, Value};
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::{path::PathBuf, str::FromStr, sync::Arc};
use tokio::sync::Mutex;
use tower::ServiceExt;
use uuid::Uuid;

static TEST_DB_LOCK: Mutex<()> = Mutex::const_new(());

fn dec(s: &str) -> Decimal {
    Decimal::from_str(s).unwrap()
}

struct TestHarness {
    app: Router,
    pool: PgPool,
    admin: UserPublic,
    partner: UserPublic,
    admin_token: String,
    partner_token: String,
}

async fn setup_test_harness() -> TestHarness {
    dotenvy::dotenv().ok();
    let database_url = std::env::var("DATABASE_URL")
        .expect("DATABASE_URL must be set to run ledger_integration tests");

    let pool = PgPoolOptions::new()
        .max_connections(5)
        .connect(&database_url)
        .await
        .expect("connect postgres");

    sqlx::migrate!("./migrations")
        .run(&pool)
        .await
        .expect("run migrations");

    sqlx::query(
        "TRUNCATE operation_legs, audit_events, operation_comments, attachments,
                  notifications, operations, refresh_tokens, device_tokens, fx_rates, users
         RESTART IDENTITY CASCADE",
    )
    .execute(&pool)
    .await
    .expect("truncate test tables");

    // Seed deterministic FX rate (490.00 CUP per USD) so FxService falls back to DB offline.
    sqlx::query("INSERT INTO fx_rates (source, cup_per_usd) VALUES ('yadio', 490.00)")
        .execute(&pool)
        .await
        .expect("seed fx rate");

    let pass_hash = hash_password("test-password-123").await.expect("hash");

    let admin_id: Uuid = sqlx::query_scalar(
        "INSERT INTO users (username, display_name, role, password_hash)
         VALUES ('admin', 'Administrador', 'admin', $1)
         RETURNING id",
    )
    .bind(&pass_hash)
    .fetch_one(&pool)
    .await
    .expect("seed admin");

    let partner_id: Uuid = sqlx::query_scalar(
        "INSERT INTO users (username, display_name, role, password_hash)
         VALUES ('partner', 'Socio Cuba', 'partner', $1)
         RETURNING id",
    )
    .bind(&pass_hash)
    .fetch_one(&pool)
    .await
    .expect("seed partner");

    let admin = UserPublic {
        id: admin_id,
        username: "admin".into(),
        display_name: "Administrador".into(),
        role: UserRole::Admin,
    };
    let partner = UserPublic {
        id: partner_id,
        username: "partner".into(),
        display_name: "Socio Cuba".into(),
        role: UserRole::Partner,
    };

    let jwt_secret = "integration-test-jwt-secret-key-at-least-32-chars";
    let admin_token = generate_access_token(&admin, jwt_secret).expect("admin jwt");
    let partner_token = generate_access_token(&partner, jwt_secret).expect("partner jwt");

    let config = Arc::new(Config {
        database_url,
        bind_addr: "127.0.0.1:0".into(),
        jwt_secret: jwt_secret.into(),
        uploads_dir: PathBuf::from("/tmp/contabilidad-test-uploads"),
        cors_allowed_origins: Vec::new(),
        init_admin_user: None,
        init_admin_pass: None,
        init_partner_user: None,
        init_partner_pass: None,
        fcm_project_id: None,
        fcm_service_account_path: None,
    });

    // Point Yadio URL to an unreachable local port so tests never hit the network
    // and always use the seeded DB FX rate deterministically.
    let fx = Arc::new(FxService::with_url(
        pool.clone(),
        "http://127.0.0.1:1/rate/CUP/USD",
    ));
    let notifications = Arc::new(NotificationService::new(Arc::new(NoopPushNotifier)));

    let state = AppState {
        pool: pool.clone(),
        config,
        fx,
        notifications,
    };

    TestHarness {
        app: build_router(state),
        pool,
        admin,
        partner,
        admin_token,
        partner_token,
    }
}

async fn send_json(
    app: &Router,
    method: Method,
    uri: &str,
    token: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let builder = Request::builder()
        .method(method)
        .uri(uri)
        .header(header::AUTHORIZATION, format!("Bearer {token}"));

    let req = match body {
        Some(payload) => builder
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(payload.to_string()))
            .unwrap(),
        None => builder.body(Body::empty()).unwrap(),
    };

    let resp = app.clone().oneshot(req).await.expect("oneshot request");
    let status = resp.status();
    let bytes = to_bytes(resp.into_body(), 1024 * 1024)
        .await
        .expect("read body");
    let json_val: Value = if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes).unwrap_or_else(|e| {
            panic!(
                "invalid json response ({status}): {e}; raw={}",
                String::from_utf8_lossy(&bytes)
            )
        })
    };
    (status, json_val)
}

fn parse_dto<T: DeserializeOwned>(val: Value) -> T {
    serde_json::from_value(val).expect("deserialize DTO")
}

async fn get_balances(app: &Router, token: &str) -> AccountsBalancesResponse {
    let (status, val) = send_json(app, Method::GET, "/api/accounts/balances", token, None).await;
    assert_eq!(status, StatusCode::OK, "balances error: {val}");
    parse_dto(val)
}

fn account_balance<'a>(
    resp: &'a AccountsBalancesResponse,
    code: &str,
) -> &'a contabilidad_backend::accounts::AccountBalanceDto {
    resp.accounts
        .iter()
        .find(|a| a.code == code)
        .unwrap_or_else(|| panic!("account {code} missing"))
}

#[tokio::test]
async fn scenario_1_remittance_with_delivery_fee_usd_and_cup() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // Seed starting cash: 500.00 USD and 100,000.00 CUP via admin adjustment
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations/adjustment",
        &h.admin_token,
        Some(json!({
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "signed_amount": "500.00",
            "business_unit": "treasury",
            "reason": "Saldo inicial USD"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations/adjustment",
        &h.admin_token,
        Some(json!({
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "signed_amount": "100000.00",
            "business_unit": "treasury",
            "reason": "Saldo inicial CUP"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    // 1A. USD remittance (100.00) + delivery fee in usd_cash (5.00)
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "100.00",
            "municipality": "Playa",
            "recipient": "María Pérez",
            "external_commission_usd": "10.00",
            "comment": "Entregar hoy",
            "delivery_fee": {
                "enabled": true,
                "account_code": "usd_cash",
                "amount": "5.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "usd remittance failed: {val}");
    let usd_remit: OperationDto = parse_dto(val);
    assert_eq!(usd_remit.status, OpStatus::Pending);
    assert_eq!(usd_remit.children_summary.len(), 1);
    assert_eq!(
        usd_remit.children_summary[0].op_type,
        OpType::PartnerDeliveryFee
    );
    assert_eq!(usd_remit.children_summary[0].amount, dec("-5.00"));

    let balances = get_balances(&h.app, &h.partner_token).await;
    let usd = account_balance(&balances, "usd_cash");
    assert_eq!(usd.floating_out, dec("105.00"));
    assert_eq!(usd.physical_balance, dec("500.00"));
    assert_eq!(usd.available_balance, dec("395.00"));
    assert_eq!(usd.projected_balance, dec("395.00"));

    // Confirm USD remittance as partner (confirm_children defaults to true)
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", usd_remit.id),
        &h.partner_token,
        Some(json!({ "confirm_children": true, "comment": "Entregada" })),
    )
    .await;
    assert_eq!(st, StatusCode::OK, "confirm usd remit failed: {val}");
    let confirmed_usd: OperationDto = parse_dto(val);
    assert_eq!(confirmed_usd.status, OpStatus::Completed);
    assert_eq!(confirmed_usd.children_summary[0].status, OpStatus::Completed);

    let balances = get_balances(&h.app, &h.admin_token).await;
    let usd = account_balance(&balances, "usd_cash");
    assert_eq!(usd.floating_out, dec("0.00"));
    assert_eq!(usd.completed_balance, dec("395.00"));
    assert_eq!(usd.physical_balance, dec("395.00"));
    assert_eq!(usd.available_balance, dec("395.00"));

    // 1B. CUP remittance (49000.00) + delivery fee in cup_cash (2450.00)
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "amount": "49000.00",
            "municipality": "Centro Habana",
            "delivery_fee": {
                "enabled": true,
                "account_code": "cup_cash",
                "amount": "2450.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "cup remittance failed: {val}");
    let cup_remit: OperationDto = parse_dto(val);

    let balances = get_balances(&h.app, &h.admin_token).await;
    let cup = account_balance(&balances, "cup_cash");
    assert_eq!(cup.floating_out, dec("51450.00"));
    assert_eq!(cup.physical_balance, dec("100000.00"));
    assert_eq!(cup.available_balance, dec("48550.00"));

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", cup_remit.id),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let balances = get_balances(&h.app, &h.admin_token).await;
    let cup = account_balance(&balances, "cup_cash");
    assert_eq!(cup.floating_out, dec("0.00"));
    assert_eq!(cup.physical_balance, dec("48550.00"));
    assert_eq!(cup.available_balance, dec("48550.00"));
}

#[tokio::test]
async fn scenario_2_funding_pending_floating_in_to_completed() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "funding",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_clasica",
            "amount": "500.00",
            "comment": "Envío semanal"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "funding failed: {val}");
    let funding: OperationDto = parse_dto(val);
    assert_eq!(funding.status, OpStatus::Pending);

    let balances = get_balances(&h.app, &h.admin_token).await;
    let clasica = account_balance(&balances, "usd_clasica");
    assert_eq!(clasica.floating_in, dec("500.00"));
    assert_eq!(clasica.completed_balance, dec("0.00"));
    assert_eq!(clasica.physical_balance, dec("0.00"));
    assert_eq!(clasica.available_balance, dec("0.00"));
    assert_eq!(clasica.projected_balance, dec("500.00"));

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", funding.id),
        &h.partner_token,
        Some(json!({})),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let confirmed: OperationDto = parse_dto(val);
    assert_eq!(confirmed.status, OpStatus::Completed);
    assert_eq!(confirmed.confirmed_by.unwrap().id, h.partner.id);

    let balances = get_balances(&h.app, &h.admin_token).await;
    let clasica = account_balance(&balances, "usd_clasica");
    assert_eq!(clasica.floating_in, dec("0.00"));
    assert_eq!(clasica.completed_balance, dec("500.00"));
    assert_eq!(clasica.physical_balance, dec("500.00"));
    assert_eq!(clasica.available_balance, dec("500.00"));
    assert_eq!(clasica.projected_balance, dec("500.00"));
}

#[tokio::test]
async fn scenario_3_moto_rental_mn_with_partner_commission() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "moto_rental_mn",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "amount": "20000.00",
            "status": "completed",
            "comment": "Semana 50 moto #1",
            "partner_commission": {
                "enabled": true,
                "pct": "20.00",
                "amount": "4000.00",
                "account_code": "cup_cash"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "moto_rental_mn failed: {val}");
    let rental: OperationDto = parse_dto(val);
    assert_eq!(rental.status, OpStatus::Completed);
    assert_eq!(rental.legs[0].amount, dec("20000.00"));
    assert_eq!(rental.children_summary.len(), 1);
    assert_eq!(
        rental.children_summary[0].op_type,
        OpType::PartnerCommission
    );
    assert_eq!(rental.children_summary[0].status, OpStatus::Completed);
    assert_eq!(rental.children_summary[0].amount, dec("-4000.00"));

    let balances = get_balances(&h.app, &h.admin_token).await;
    let cup = account_balance(&balances, "cup_cash");
    assert_eq!(cup.completed_balance, dec("16000.00"));
    assert_eq!(cup.physical_balance, dec("16000.00"));
    assert_eq!(cup.available_balance, dec("16000.00"));
}

#[tokio::test]
async fn scenario_4_foreign_rental_and_deposit_settlement_zero_partial_full_damage() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // Helper closure-style block for the 3 damage cases: $0, $30, $200.
    // Cumulative expected completed_balance in usd_cash:
    // Case 1 ($0 damage):   +120 rental + (200 - 200) deposit = 120
    // Case 2 ($30 damage):  +120 rental + (200 - 170) deposit = 150 -> total 270
    // Case 3 ($200 damage): +120 rental + (200 - 0)   deposit = 320 -> total 590
    let cases = [
        ("0.00", "120.00", true, false),
        ("30.00", "270.00", true, true),
        ("200.00", "590.00", false, true),
    ];

    for (idx, (damage_str, expected_completed, expect_refund, expect_damage)) in
        cases.iter().enumerate()
    {
        // Create pending reservation with security deposit
        let (st, val) = send_json(
            &h.app,
            Method::POST,
            "/api/operations",
            &h.partner_token,
            Some(json!({
                "op_type": "moto_rental_foreign",
                "idempotency_key": Uuid::new_v4(),
                "account_code": "usd_cash",
                "amount": "120.00",
                "status": "pending",
                "comment": format!("Reserva turista #{idx}"),
                "security_deposit": {
                    "enabled": true,
                    "account_code": "usd_cash",
                    "amount": "200.00"
                }
            })),
        )
        .await;
        assert_eq!(st, StatusCode::CREATED, "foreign rental failed: {val}");
        let rental: OperationDto = parse_dto(val);
        let deposit_id = rental.children_summary[0].id;
        assert_eq!(rental.status, OpStatus::Pending);
        assert_eq!(rental.children_summary[0].status, OpStatus::Pending);

        // Move pending -> held (tourist arrives & pays)
        let (st, val) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/hold", rental.id),
            &h.partner_token,
            None,
        )
        .await;
        assert_eq!(st, StatusCode::OK, "hold failed: {val}");
        let held_rental: OperationDto = parse_dto(val);
        assert_eq!(held_rental.status, OpStatus::Held);
        assert_eq!(held_rental.children_summary[0].status, OpStatus::Held);

        let balances = get_balances(&h.app, &h.admin_token).await;
        let usd = account_balance(&balances, "usd_cash");
        assert_eq!(usd.held_balance, dec("320.00"));

        // Confirm rental (rental -> completed, deposit MUST stay held!)
        let (st, val) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/confirm", rental.id),
            &h.partner_token,
            Some(json!({ "confirm_children": true })),
        )
        .await;
        assert_eq!(st, StatusCode::OK, "confirm rental failed: {val}");
        let confirmed_rental: OperationDto = parse_dto(val);
        assert_eq!(confirmed_rental.status, OpStatus::Completed);
        assert_eq!(confirmed_rental.children_summary[0].status, OpStatus::Held);

        // Trying to confirm held security_deposit directly must fail
        let (st, _) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/confirm", deposit_id),
            &h.partner_token,
            None,
        )
        .await;
        assert_eq!(st, StatusCode::CONFLICT);

        // Reject out-of-range damage_amount
        let (st, _) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/settle-deposit", deposit_id),
            &h.partner_token,
            Some(json!({ "damage_amount": "250.00" })),
        )
        .await;
        assert_eq!(st, StatusCode::BAD_REQUEST);

        // Settle deposit
        let (st, val) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/settle-deposit", deposit_id),
            &h.partner_token,
            Some(json!({
                "damage_amount": damage_str,
                "refund_account_code": "usd_cash",
                "damage_reason": "Prueba de liquidación"
            })),
        )
        .await;
        assert_eq!(st, StatusCode::OK, "settle deposit failed: {val}");
        let settled: OperationDto = parse_dto(val);
        assert_eq!(settled.status, OpStatus::Completed);
        assert_eq!(
            settled
                .children_summary
                .iter()
                .any(|c| c.op_type == OpType::DepositRefund),
            *expect_refund
        );
        assert_eq!(
            settled
                .children_summary
                .iter()
                .any(|c| c.op_type == OpType::DamageCharge),
            *expect_damage
        );

        // Verify damage_charge has affects_balance = false
        let (st, detail_val) = send_json(
            &h.app,
            Method::GET,
            &format!("/api/operations/{}", deposit_id),
            &h.admin_token,
            None,
        )
        .await;
        assert_eq!(st, StatusCode::OK);
        let detail: OperationDetailDto = parse_dto(detail_val);
        for child in &detail.children {
            if child.op_type == OpType::DamageCharge {
                assert!(!child.legs[0].affects_balance);
            } else if child.op_type == OpType::DepositRefund {
                assert!(child.legs[0].affects_balance);
            }
        }

        // Verify physical & completed balance matches exact cash on hand (no double count!)
        let balances = get_balances(&h.app, &h.admin_token).await;
        let usd = account_balance(&balances, "usd_cash");
        assert_eq!(usd.held_balance, dec("0.00"));
        assert_eq!(usd.completed_balance, dec(expected_completed));
        assert_eq!(usd.physical_balance, dec(expected_completed));
        assert_eq!(usd.available_balance, dec(expected_completed));

        // Double settle must fail with 409 Conflict
        let (st, _) = send_json(
            &h.app,
            Method::POST,
            &format!("/api/operations/{}/settle-deposit", deposit_id),
            &h.partner_token,
            Some(json!({ "damage_amount": "0.00" })),
        )
        .await;
        assert_eq!(st, StatusCode::CONFLICT);
    }
}

#[tokio::test]
async fn scenario_5_swaps_fx_pnl_and_pending_override() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // 1. USD -> CUP: 200 USD -> 100,000 CUP @ ref 490 => +4.08 USD
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "swap",
            "idempotency_key": Uuid::new_v4(),
            "from_account_code": "usd_cash",
            "from_amount": "200.00",
            "to_account_code": "cup_cash",
            "to_amount": "100000.00",
            "status": "completed"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "swap usd->cup failed: {val}");
    let s1: OperationDto = parse_dto(val);
    assert_eq!(s1.fx_pnl_usd, Some(dec("4.08")));
    assert_eq!(s1.effective_fx_rate, Some(dec("500.0000")));
    assert_eq!(s1.reference_fx_rate, Some(dec("490.0000")));
    assert_eq!(s1.legs.len(), 2);
    assert_eq!(s1.legs[0].amount, dec("-200.00"));
    assert_eq!(s1.legs[1].amount, dec("100000.00"));

    // 2. CUP -> USD: 96,000 CUP -> 200 USD @ ref 490 => +4.08 USD
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "swap",
            "idempotency_key": Uuid::new_v4(),
            "from_account_code": "cup_cash",
            "from_amount": "96000.00",
            "to_account_code": "usd_cash",
            "to_amount": "200.00",
            "status": "completed"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "swap cup->usd failed: {val}");
    let s2: OperationDto = parse_dto(val);
    assert_eq!(s2.fx_pnl_usd, Some(dec("4.08")));
    assert_eq!(s2.effective_fx_rate, Some(dec("480.0000")));

    // 3. USD Cash -> USD Clasica: 200 USD -> 196 USD => -4.00 USD
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "swap",
            "idempotency_key": Uuid::new_v4(),
            "from_account_code": "usd_cash",
            "from_amount": "200.00",
            "to_account_code": "usd_clasica",
            "to_amount": "196.00",
            "status": "completed"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "swap usd->clasica failed: {val}");
    let s3: OperationDto = parse_dto(val);
    assert_eq!(s3.fx_pnl_usd, Some(dec("-4.00")));
    assert_eq!(s3.effective_fx_rate, None);

    // 4. Pending swap confirmed with to_amount_override
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "swap",
            "idempotency_key": Uuid::new_v4(),
            "from_account_code": "usd_cash",
            "from_amount": "100.00",
            "to_account_code": "cup_cash",
            "to_amount": "49000.00",
            "status": "pending"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let s4: OperationDto = parse_dto(val);
    assert_eq!(s4.fx_pnl_usd, Some(dec("0.00")));

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", s4.id),
        &h.partner_token,
        Some(json!({ "to_amount_override": "50000.00" })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let s4_confirmed: OperationDto = parse_dto(val);
    assert_eq!(s4_confirmed.status, OpStatus::Completed);
    assert_eq!(s4_confirmed.fx_pnl_usd, Some(dec("2.04")));
    assert_eq!(s4_confirmed.effective_fx_rate, Some(dec("500.0000")));
    assert_eq!(s4_confirmed.legs[1].amount, dec("50000.00"));
}

#[tokio::test]
async fn scenario_6_idempotency_permissions_review_cancel_reversal_and_filters() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // 1. Partner permissions: cannot create remittance, funding, or adjustment
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "50.00"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "funding",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "50.00"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations/adjustment",
        &h.partner_token,
        Some(json!({
            "account_code": "usd_cash",
            "signed_amount": "10.00",
            "business_unit": "general",
            "reason": "No autorizado"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    // 2. Idempotency: duplicate POST returns 200 OK without duplicating legs
    let idem_key = Uuid::new_v4();
    let payload = json!({
        "op_type": "maintenance",
        "idempotency_key": idem_key,
        "account_code": "cup_cash",
        "amount": "8000.00",
        "status": "completed",
        "comment": "Cambio de aceite"
    });
    let (st1, v1) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(payload.clone()),
    )
    .await;
    assert_eq!(st1, StatusCode::CREATED);
    let op1: OperationDto = parse_dto(v1);

    let (st2, v2) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(payload),
    )
    .await;
    assert_eq!(st2, StatusCode::OK);
    let op2: OperationDto = parse_dto(v2);
    assert_eq!(op1.id, op2.id);
    assert_eq!(op1.folio, op2.folio);

    let balances = get_balances(&h.app, &h.admin_token).await;
    assert_eq!(
        account_balance(&balances, "cup_cash").completed_balance,
        dec("-8000.00")
    );

    // 3. Self-review blocked (400), cross-review allowed (200)
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/review", op1.id),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);

    // Unreviewed filter from admin perspective shows op1; from partner perspective does not
    let (st, list_admin) = send_json(
        &h.app,
        Method::GET,
        "/api/operations?unreviewed_only=true",
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let parsed_admin: OperationListResponse = parse_dto(list_admin);
    assert_eq!(parsed_admin.total, 1);
    assert_eq!(parsed_admin.items[0].id, op1.id);

    let (st, list_partner) = send_json(
        &h.app,
        Method::GET,
        "/api/operations?unreviewed_only=true",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let parsed_partner: OperationListResponse = parse_dto(list_partner);
    assert_eq!(parsed_partner.total, 0);

    let (st, rev_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/review", op1.id),
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let reviewed: OperationDto = parse_dto(rev_val);
    assert_eq!(reviewed.reviewed_by.unwrap().id, h.admin.id);

    // 4. Partner cannot reverse (403); Admin reverses once (200) and double reverse is blocked (409)
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/reverse", op1.id),
        &h.partner_token,
        Some(json!({ "reason": "Intento partner" })),
    )
    .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    let (st, rev_op_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/reverse", op1.id),
        &h.admin_token,
        Some(json!({ "reason": "Error de monto" })),
    )
    .await;
    assert_eq!(st, StatusCode::OK, "reverse failed: {rev_op_val}");
    let reversal: OperationDto = parse_dto(rev_op_val);
    assert_eq!(reversal.op_type, OpType::Adjustment);
    assert_eq!(reversal.reverses_operation_id, Some(op1.id));
    assert_eq!(reversal.legs[0].amount, dec("8000.00"));

    // Balance restored to 0.00
    let balances = get_balances(&h.app, &h.admin_token).await;
    assert_eq!(
        account_balance(&balances, "cup_cash").completed_balance,
        dec("0.00")
    );

    // Double reversal blocked
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/reverse", op1.id),
        &h.admin_token,
        Some(json!({ "reason": "Segundo reverso" })),
    )
    .await;
    assert_eq!(st, StatusCode::CONFLICT);

    // 5. Cancel permissions & child cascade
    let (st, admin_remit_val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "100.00",
            "municipality": "Playa",
            "delivery_fee": { "enabled": true, "account_code": "usd_cash", "amount": "5.00" }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let admin_remit: OperationDto = parse_dto(admin_remit_val);

    // Partner cannot cancel admin's pending remittance
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/cancel", admin_remit.id),
        &h.partner_token,
        Some(json!({ "reason": "No puedo cancelar ajena" })),
    )
    .await;
    assert_eq!(st, StatusCode::FORBIDDEN);

    // Admin cancels remittance -> cancels child partner_delivery_fee too
    let (st, cancel_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/cancel", admin_remit.id),
        &h.admin_token,
        Some(json!({ "reason": "Cliente canceló" })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let cancelled: OperationDto = parse_dto(cancel_val);
    assert_eq!(cancelled.status, OpStatus::Cancelled);
    assert_eq!(cancelled.children_summary[0].status, OpStatus::Cancelled);

    // Confirming a cancelled op is rejected (409)
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", admin_remit.id),
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::CONFLICT);

    // 6. Combined filters on GET /api/operations + GET /api/operations/{id}
    let (st, filtered_val) = send_json(
        &h.app,
        Method::GET,
        "/api/operations?status=completed&business_unit=bitride&account_code=cup_cash&op_type=maintenance,adjustment&q=aceite",
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let filtered: OperationListResponse = parse_dto(filtered_val);
    assert_eq!(filtered.total, 1);
    assert_eq!(filtered.items[0].id, op1.id);

    let (st, detail_val) = send_json(
        &h.app,
        Method::GET,
        &format!("/api/operations/{}", admin_remit.id),
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let detail: OperationDetailDto = parse_dto(detail_val);
    assert_eq!(detail.children.len(), 1);
    assert_eq!(detail.audit_events.len(), 2); // created + cancelled

    // Keep unused pool reference clean
    assert!(!h.pool.is_closed());
}

#[tokio::test]
async fn scenario_7_remittance_number_mixed_payout_and_linked_delivery_fee() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // Seed initial balances and advance folio so folio != remittance_number
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations/adjustment",
        &h.admin_token,
        Some(json!({
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "signed_amount": "500.00",
            "business_unit": "treasury",
            "reason": "Saldo inicial USD"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations/adjustment",
        &h.admin_token,
        Some(json!({
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "signed_amount": "100000.00",
            "business_unit": "treasury",
            "reason": "Saldo inicial CUP"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    // Remittance #1 (simple USD) -> folio = 3, remittance_number = 1
    let (st, val1) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "50.00",
            "municipality": "Playa"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "remittance 1 failed: {val1}");
    let rem1: OperationDto = parse_dto(val1);
    assert_eq!(rem1.remittance_number, Some(1));
    assert!(rem1.folio > 1, "folio should be independent of remittance_number");

    // Non-remittance op in between to further separate folio from remittance_number
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "funding",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_clasica",
            "amount": "200.00"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    // Reject invalid mixed payout (same account_code)
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "100.00",
            "second_payout": {
                "account_code": "usd_cash",
                "amount": "25.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);

    // Remittance #2 (mixed payout: $100 USD en usd_cash + 25,000 CUP en cup_cash + $5 delivery_fee)
    let (st, val2) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "100.00",
            "municipality": "Vedado",
            "recipient": "Carlos Ruiz",
            "second_payout": {
                "account_code": "cup_cash",
                "amount": "25000.00"
            },
            "delivery_fee": {
                "enabled": true,
                "account_code": "usd_cash",
                "amount": "5.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "mixed remittance failed: {val2}");
    let rem2: OperationDto = parse_dto(val2);
    assert_eq!(rem2.remittance_number, Some(2));
    assert_ne!(rem2.folio, 2);
    assert_eq!(rem2.legs.len(), 2);
    assert_eq!(rem2.children_summary.len(), 1);
    let delivery_child_id = rem2.children_summary[0].id;
    assert_eq!(
        rem2.children_summary[0].op_type,
        OpType::PartnerDeliveryFee
    );

    // Verify floating_out and completed_balance on both accounts while pending
    let balances = get_balances(&h.app, &h.partner_token).await;
    let usd = account_balance(&balances, "usd_cash");
    let cup = account_balance(&balances, "cup_cash");
    // rem1 (50) + rem2 usd leg (100) + rem2 delivery fee (5) = 155.00
    assert_eq!(usd.floating_out, dec("155.00"));
    assert_eq!(usd.completed_balance, dec("500.00"));
    assert_eq!(cup.floating_out, dec("25000.00"));
    assert_eq!(cup.completed_balance, dec("100000.00"));

    // exclude_linked_children=true hides the pending linked partner_delivery_fee
    let (st, list_all) = send_json(
        &h.app,
        Method::GET,
        "/api/operations?status=pending",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let all_pending: OperationListResponse = parse_dto(list_all);
    assert!(all_pending
        .items
        .iter()
        .any(|o| o.id == delivery_child_id && o.op_type == OpType::PartnerDeliveryFee));

    let (st, list_excl) = send_json(
        &h.app,
        Method::GET,
        "/api/operations?status=pending&exclude_linked_children=true",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let filtered_pending: OperationListResponse = parse_dto(list_excl);
    assert!(!filtered_pending
        .items
        .iter()
        .any(|o| o.id == delivery_child_id));
    assert!(filtered_pending.items.iter().any(|o| o.id == rem2.id));

    // Confirming child partner_delivery_fee before parent remittance must fail with 409 Conflict
    let (st, err_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{delivery_child_id}/confirm"),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::CONFLICT, "expected 409 conflict: {err_val}");

    // Confirming parent remittance confirms both parent and linked delivery fee child
    let (st, conf_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", rem2.id),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK, "confirm mixed rem2 failed: {conf_val}");
    let confirmed_rem2: OperationDto = parse_dto(conf_val);
    assert_eq!(confirmed_rem2.status, OpStatus::Completed);
    assert_eq!(confirmed_rem2.remittance_number, Some(2));
    assert_eq!(confirmed_rem2.children_summary[0].status, OpStatus::Completed);

    // Verify completed_balance and floating_out on both accounts after confirmation
    let balances_after = get_balances(&h.app, &h.admin_token).await;
    let usd_after = account_balance(&balances_after, "usd_cash");
    let cup_after = account_balance(&balances_after, "cup_cash");
    assert_eq!(usd_after.floating_out, dec("50.00")); // only rem1 remains pending
    assert_eq!(usd_after.completed_balance, dec("395.00")); // 500 - 100 - 5
    assert_eq!(cup_after.floating_out, dec("0.00"));
    assert_eq!(cup_after.completed_balance, dec("75000.00")); // 100000 - 25000
}
