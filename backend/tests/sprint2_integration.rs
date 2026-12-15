use axum::{
    body::{to_bytes, Body},
    http::{header, Method, Request, StatusCode},
    Router,
};
use chrono::{Duration as ChronoDuration, SecondsFormat, TimeZone, Utc};
use contabilidad_backend::{
    auth::{generate_access_token, hash_password, UserPublic, UserRole},
    build_router,
    config::Config,
    fx::FxService,
    notifications::{
        DeviceTokenDto, MarkAllReadResponse, NoopPushNotifier, NotificationDto,
        NotificationListResponse, NotificationService,
    },
    operations::models::{
        AttachmentDto, CommentDto, OperationDetailDto, OperationDto,
    },
    stats::{StatsSummaryResponse, StatsTimeseriesResponse, TimeBucket},
    AppState,
};
use futures_util::StreamExt;
use rust_decimal::Decimal;
use serde::de::DeserializeOwned;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use sqlx::postgres::PgPoolOptions;
use std::{path::PathBuf, str::FromStr, sync::Arc, time::Duration};
use tokio::sync::Mutex;
use tower::ServiceExt;
use uuid::Uuid;

static TEST_DB_LOCK: Mutex<()> = Mutex::const_new(());

fn dec(s: &str) -> Decimal {
    Decimal::from_str(s).unwrap()
}

struct TestHarness {
    app: Router,
    admin_token: String,
    partner_token: String,
    uploads_dir: PathBuf,
}

async fn setup_test_harness(fx_rate: &str) -> TestHarness {
    dotenvy::dotenv().ok();
    let database_url = std::env::var("DATABASE_URL")
        .expect("DATABASE_URL must be set to run sprint2_integration tests");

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

    sqlx::query("INSERT INTO fx_rates (source, cup_per_usd) VALUES ('yadio', $1)")
        .bind(dec(fx_rate))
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

    let uploads_dir = PathBuf::from("/tmp/contabilidad-sprint2-test-uploads");
    let _ = tokio::fs::remove_dir_all(&uploads_dir).await;
    tokio::fs::create_dir_all(&uploads_dir)
        .await
        .expect("create test uploads_dir");

    let config = Arc::new(Config {
        database_url,
        bind_addr: "127.0.0.1:0".into(),
        jwt_secret: jwt_secret.into(),
        uploads_dir: uploads_dir.clone(),
        cors_allowed_origins: Vec::new(),
        init_admin_user: None,
        init_admin_pass: None,
        init_partner_user: None,
        init_partner_pass: None,
        fcm_project_id: None,
        fcm_service_account_path: None,
    });

    let fx = Arc::new(FxService::with_url(
        pool.clone(),
        "http://127.0.0.1:1/rate/CUP/USD",
    ));
    let notifications = Arc::new(NotificationService::new(Arc::new(NoopPushNotifier)));

    let state = AppState {
        pool,
        config,
        fx,
        notifications,
    };

    TestHarness {
        app: build_router(state),
        admin_token,
        partner_token,
        uploads_dir,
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
    let bytes = to_bytes(resp.into_body(), 2 * 1024 * 1024)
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

async fn send_raw(
    app: &Router,
    method: Method,
    uri: &str,
    token: Option<&str>,
) -> (StatusCode, Option<String>, Vec<u8>) {
    let mut builder = Request::builder().method(method).uri(uri);
    if let Some(tok) = token {
        builder = builder.header(header::AUTHORIZATION, format!("Bearer {tok}"));
    }
    let req = builder.body(Body::empty()).unwrap();
    let resp = app.clone().oneshot(req).await.expect("oneshot raw");
    let status = resp.status();
    let content_type = resp
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let bytes = to_bytes(resp.into_body(), 10 * 1024 * 1024)
        .await
        .expect("read raw bytes")
        .to_vec();
    (status, content_type, bytes)
}

fn build_multipart_body(
    boundary: &str,
    field_name: &str,
    filename: &str,
    file_mime: &str,
    file_bytes: &[u8],
    caption: Option<&str>,
) -> Vec<u8> {
    let mut body = Vec::new();
    if let Some(cap) = caption {
        body.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        body.extend_from_slice(b"Content-Disposition: form-data; name=\"caption\"\r\n\r\n");
        body.extend_from_slice(cap.as_bytes());
        body.extend_from_slice(b"\r\n");
    }
    body.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
    body.extend_from_slice(
        format!(
            "Content-Disposition: form-data; name=\"{field_name}\"; filename=\"{filename}\"\r\n"
        )
        .as_bytes(),
    );
    body.extend_from_slice(format!("Content-Type: {file_mime}\r\n\r\n").as_bytes());
    body.extend_from_slice(file_bytes);
    body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    body
}

async fn upload_test_attachment(
    app: &Router,
    token: &str,
    op_id: Uuid,
    filename: &str,
    file_mime: &str,
    file_bytes: &[u8],
    caption: Option<&str>,
) -> AttachmentDto {
    let boundary = "----ContabilidadTestBoundary7MA4YWxkTrZu0gW";
    let payload =
        build_multipart_body(boundary, "file", filename, file_mime, file_bytes, caption);

    let req = Request::builder()
        .method(Method::POST)
        .uri(format!("/api/operations/{op_id}/attachments"))
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(
            header::CONTENT_TYPE,
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(Body::from(payload))
        .unwrap();

    let resp = app.clone().oneshot(req).await.expect("upload oneshot");
    let status = resp.status();
    let bytes = to_bytes(resp.into_body(), 1024 * 1024)
        .await
        .expect("upload body");
    assert_eq!(
        status,
        StatusCode::CREATED,
        "upload failed: {}",
        String::from_utf8_lossy(&bytes)
    );
    serde_json::from_slice(&bytes).expect("parse AttachmentDto")
}

fn make_test_image(width: u32, height: u32, format: image::ImageFormat) -> Vec<u8> {
    let mut img = image::RgbaImage::new(width, height);
    for (x, y, pixel) in img.enumerate_pixels_mut() {
        *pixel = image::Rgba([(x % 256) as u8, (y % 256) as u8, 64, 255]);
    }
    let mut buf = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(img)
        .write_to(&mut buf, format)
        .expect("encode test image");
    buf.into_inner()
}

fn parse_dto<T: DeserializeOwned>(val: Value) -> T {
    serde_json::from_value(val).expect("deserialize DTO")
}

#[tokio::test]
async fn sprint2_attachments_sha256_authenticated_download_and_comments() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness("490.00").await;

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "150.00",
            "municipality": "Playa",
            "recipient": "Carlos Gómez"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "create remittance failed: {val}");
    let remit: OperationDto = parse_dto(val);

    // Valid PNG > 1400px -> compressed & resized to JPEG <= 1400px
    let png_bytes = make_test_image(1600, 1200, image::ImageFormat::Png);

    let att = upload_test_attachment(
        &h.app,
        &h.partner_token,
        remit.id,
        "comprobante.png",
        "image/png",
        &png_bytes,
        Some("Foto entrega en Playa"),
    )
    .await;

    assert_eq!(att.operation_id, remit.id);
    assert_eq!(att.original_name, "comprobante.jpg");
    assert_eq!(att.mime_type, "image/jpeg");
    assert!(att.size_bytes > 0);
    assert_eq!(att.caption.as_deref(), Some("Foto entrega en Playa"));

    // Unauthenticated download must fail with 401
    let (st_unauth, _, _) = send_raw(
        &h.app,
        Method::GET,
        &format!("/api/attachments/{}", att.id),
        None,
    )
    .await;
    assert_eq!(st_unauth, StatusCode::UNAUTHORIZED);

    // Authenticated download returns compressed JPEG bytes matching stored size & sha256
    let (st_dl, ct_dl, dl_bytes) = send_raw(
        &h.app,
        Method::GET,
        &format!("/api/attachments/{}", att.id),
        Some(&h.admin_token),
    )
    .await;
    assert_eq!(st_dl, StatusCode::OK);
    assert_eq!(ct_dl.as_deref(), Some("image/jpeg"));
    assert_eq!(dl_bytes.len() as i64, att.size_bytes);
    let expected_sha256 = hex::encode(Sha256::digest(&dl_bytes));
    assert_eq!(att.sha256, expected_sha256);
    let decoded = image::load_from_memory(&dl_bytes).expect("valid compressed jpeg");
    assert_eq!(decoded.width(), 1400);
    assert_eq!(decoded.height(), 1050);

    // Add comment to operation
    let (st_c, val_c) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/comments", remit.id),
        &h.partner_token,
        Some(json!({ "body": "Entregado al destinatario con carnet verificado." })),
    )
    .await;
    assert_eq!(st_c, StatusCode::CREATED, "comment failed: {val_c}");
    let comment: CommentDto = parse_dto(val_c);
    assert_eq!(comment.operation_id, remit.id);
    assert_eq!(
        comment.body,
        "Entregado al destinatario con carnet verificado."
    );

    // Verify operation detail reflects attachment & comment
    let (st_d, val_d) = send_json(
        &h.app,
        Method::GET,
        &format!("/api/operations/{}", remit.id),
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st_d, StatusCode::OK);
    let detail: OperationDetailDto = parse_dto(val_d);
    assert_eq!(detail.operation.attachments_count, 1);
    assert_eq!(detail.operation.comments_count, 1);
    assert_eq!(detail.attachments.len(), 1);
    assert_eq!(detail.attachments[0].sha256, expected_sha256);
    assert_eq!(detail.comments.len(), 1);
    assert_eq!(
        detail.comments[0].body,
        "Entregado al destinatario con carnet verificado."
    );

    let _ = tokio::fs::remove_dir_all(&h.uploads_dir).await;
}

#[tokio::test]
async fn sprint2_device_token_notifications_spanish_sse_and_read_flow() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness("490.00").await;

    // 1. Register device token (and verify upsert on same token)
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/devices/token",
        &h.partner_token,
        Some(json!({
            "platform": "android",
            "fcm_token": "fcm-test-token-partner-001"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::OK, "device token failed: {val}");
    let tok: DeviceTokenDto = parse_dto(val);
    assert_eq!(tok.platform, "android");

    // 2. Open SSE stream for partner
    let sse_req = Request::builder()
        .method(Method::GET)
        .uri("/api/events/stream")
        .header(header::AUTHORIZATION, format!("Bearer {}", h.partner_token))
        .body(Body::empty())
        .unwrap();
    let sse_resp = h.app.clone().oneshot(sse_req).await.expect("sse oneshot");
    assert_eq!(sse_resp.status(), StatusCode::OK);
    let sse_ct = sse_resp
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    assert!(
        sse_ct.contains("text/event-stream"),
        "expected text/event-stream, got {sse_ct}"
    );
    let mut sse_stream = sse_resp.into_body().into_data_stream();

    // 3. Admin creates a pending remittance -> partner gets Spanish notification + SSE events
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "200.00",
            "municipality": "Vedado"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "remittance failed: {val}");
    let remit: OperationDto = parse_dto(val);

    let first_chunk = tokio::time::timeout(Duration::from_secs(2), sse_stream.next())
        .await
        .expect("timed out waiting for SSE chunk")
        .expect("SSE stream ended")
        .expect("SSE chunk error");
    let sse_text = String::from_utf8_lossy(&first_chunk);
    assert!(
        sse_text.contains("operation_created"),
        "expected operation_created in SSE payload: {sse_text}"
    );

    // Partner checks unread notifications
    let (st, val) = send_json(
        &h.app,
        Method::GET,
        "/api/notifications?unread_only=true&limit=20",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let partner_notifs: NotificationListResponse = parse_dto(val);
    assert_eq!(partner_notifs.unread_count, 1);
    assert_eq!(partner_notifs.items.len(), 1);
    let n1 = &partner_notifs.items[0];
    assert_eq!(n1.operation_id, Some(remit.id));
    assert_eq!(n1.kind, "remittance_pending");
    assert_eq!(n1.title, format!("Nueva remesa pendiente #{}", remit.folio));
    assert!(n1.body.contains("200.00 USD"));
    assert!(n1.read_at.is_none());

    // Admin (actor) did NOT receive self-notification
    let (st, val) = send_json(
        &h.app,
        Method::GET,
        "/api/notifications",
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let admin_notifs: NotificationListResponse = parse_dto(val);
    assert_eq!(admin_notifs.unread_count, 0);

    // 4. Mark single notification as read
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/notifications/{}/read", n1.id),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let marked: NotificationDto = parse_dto(val);
    assert!(marked.read_at.is_some());

    // 5. Partner confirms remittance -> admin receives "Operación #... confirmada"
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", remit.id),
        &h.partner_token,
        Some(json!({ "confirm_children": true })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let (st, val) = send_json(
        &h.app,
        Method::GET,
        "/api/notifications?unread_only=true",
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let admin_after: NotificationListResponse = parse_dto(val);
    assert_eq!(admin_after.unread_count, 1);
    assert_eq!(
        admin_after.items[0].title,
        format!("Operación #{} confirmada", remit.folio)
    );

    // 6. Admin creates a funding and a completed maintenance -> partner gets 2 unread, then read-all
    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "funding",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_clasica",
            "amount": "500.00"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let funding: OperationDto = parse_dto(val);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "maintenance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "amount": "2500.00",
            "status": "completed"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    let (st, val) = send_json(
        &h.app,
        Method::GET,
        "/api/notifications?unread_only=true",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let partner_unread: NotificationListResponse = parse_dto(val);
    assert_eq!(partner_unread.unread_count, 2);
    assert!(partner_unread
        .items
        .iter()
        .any(|n| n.title == format!("Nuevo fondeo en camino #{}", funding.folio)));

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/notifications/read-all",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let read_all: MarkAllReadResponse = parse_dto(val);
    assert_eq!(read_all.updated, 2);

    let (st, val) = send_json(
        &h.app,
        Method::GET,
        "/api/notifications?unread_only=true",
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let partner_after: NotificationListResponse = parse_dto(val);
    assert_eq!(partner_after.unread_count, 0);

    let _ = tokio::fs::remove_dir_all(&h.uploads_dir).await;
}

#[tokio::test]
async fn sprint2_stats_and_exports_excel_and_pdf() {
    let _guard = TEST_DB_LOCK.lock().await;
    // Seed 500.00 CUP/USD for exact arithmetic verification
    let h = setup_test_harness("500.00").await;

    let today = Utc::now().date_naive();
    let d1_date = today - ChronoDuration::days(4);
    let d2_date = today - ChronoDuration::days(2);
    let day_1 = Utc.from_utc_datetime(&d1_date.and_hms_opt(14, 0, 0).unwrap());
    let day_2 = Utc.from_utc_datetime(&d2_date.and_hms_opt(16, 0, 0).unwrap());
    let from_dt = Utc.from_utc_datetime(&(today - ChronoDuration::days(10)).and_hms_opt(0, 0, 0).unwrap());
    let to_dt = Utc.from_utc_datetime(&(today + ChronoDuration::days(1)).and_hms_opt(23, 59, 59).unwrap());
    let from_iso = from_dt.to_rfc3339_opts(SecondsFormat::Secs, true);
    let to_iso = to_dt.to_rfc3339_opts(SecondsFormat::Secs, true);

    // 1. Bitride Operating:
    //    - MotoRentalMn: 20,000.00 CUP (40.00 USD equiv) + 20% PartnerCommission: 4,000.00 CUP (8.00 USD equiv)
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
            "effective_at": day_1,
            "partner_commission": {
                "enabled": true,
                "pct": "20.00",
                "account_code": "cup_cash"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "rental mn failed: {val}");

    //    - Maintenance: 5,000.00 CUP (10.00 USD equiv)
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.partner_token,
        Some(json!({
            "op_type": "maintenance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "amount": "5000.00",
            "status": "completed",
            "effective_at": day_1
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    //    - MotoRentalForeign: 120.00 USD + SecurityDeposit 200.00 USD -> hold -> confirm -> settle 30.00 USD damage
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
            "effective_at": day_2,
            "security_deposit": {
                "enabled": true,
                "account_code": "usd_cash",
                "amount": "200.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "foreign rental failed: {val}");
    let foreign_rental: OperationDto = parse_dto(val);
    let deposit_id = foreign_rental.children_summary[0].id;

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/hold", foreign_rental.id),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", foreign_rental.id),
        &h.partner_token,
        Some(json!({ "confirm_children": true })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/settle-deposit", deposit_id),
        &h.partner_token,
        Some(json!({
            "damage_amount": "30.00",
            "refund_account_code": "usd_cash",
            "damage_reason": "Espejo roto"
        })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    // 2. Bitride Capital:
    //    - MotoPurchase: 1,500.00 USD
    //    - MotoSale: 2,000.00 USD
    //    - Investment: 100.00 USD
    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "moto_purchase",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "1500.00",
            "status": "completed",
            "effective_at": day_1
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "moto_sale",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "2000.00",
            "status": "completed",
            "effective_at": day_2
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "investment",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "usd_cash",
            "amount": "100.00",
            "status": "completed",
            "effective_at": day_2
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);

    // 3. Forte Envios:
    //    - Remittance 1: 100.00 USD + delivery_fee 5.00 USD + ext comm 10.00 USD -> confirmed WITH photo
    //    - Remittance 2: 25,000.00 CUP (50.00 USD equiv) + ext comm 4.00 USD -> confirmed WITHOUT photo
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
            "external_commission_usd": "10.00",
            "effective_at": day_1,
            "delivery_fee": {
                "enabled": true,
                "account_code": "usd_cash",
                "amount": "5.00"
            }
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let rem1: OperationDto = parse_dto(val);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", rem1.id),
        &h.partner_token,
        Some(json!({ "confirm_children": true })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    // Upload proof to rem1
    let proof_jpg = make_test_image(120, 90, image::ImageFormat::Jpeg);
    upload_test_attachment(
        &h.app,
        &h.partner_token,
        rem1.id,
        "prueba.jpg",
        "image/jpeg",
        &proof_jpg,
        None,
    )
    .await;

    let (st, val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        &h.admin_token,
        Some(json!({
            "op_type": "remittance",
            "idempotency_key": Uuid::new_v4(),
            "account_code": "cup_cash",
            "amount": "25000.00",
            "municipality": "Cerro",
            "external_commission_usd": "4.00",
            "effective_at": day_2
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let rem2: OperationDto = parse_dto(val);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", rem2.id),
        &h.partner_token,
        Some(json!({ "confirm_children": true })),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

    // 4. Treasury:
    //    - Funding: 500.00 USD -> confirmed
    //    - Swap: 200.00 USD -> 102,000.00 CUP @ ref 500 => 204.00 - 200.00 = +4.00 USD PnL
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
            "effective_at": day_1
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED);
    let funding: OperationDto = parse_dto(val);

    let (st, _) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/operations/{}/confirm", funding.id),
        &h.partner_token,
        Some(json!({})),
    )
    .await;
    assert_eq!(st, StatusCode::OK);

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
            "to_amount": "102000.00",
            "status": "completed",
            "effective_at": day_2
        })),
    )
    .await;
    assert_eq!(st, StatusCode::CREATED, "swap failed: {val}");

    // 5. Verify GET /api/stats/summary
    let (st, val) = send_json(
        &h.app,
        Method::GET,
        &format!("/api/stats/summary?from={from_iso}&to={to_iso}"),
        &h.admin_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK, "stats summary failed: {val}");
    let summary: StatsSummaryResponse = parse_dto(val);

    assert_eq!(summary.reference_fx_rate, dec("500.00"));

    // Bitride Operating: 40 + 120 + 30 - 8 - 10 = 172.00
    assert_eq!(summary.bitride_operating.rentals_mn_cup, dec("20000.00"));
    assert_eq!(summary.bitride_operating.rentals_mn_usd_equiv, dec("40.00"));
    assert_eq!(summary.bitride_operating.rentals_foreign_usd, dec("120.00"));
    assert_eq!(summary.bitride_operating.damage_charges_usd, dec("30.00"));
    assert_eq!(summary.bitride_operating.partner_commission_cup, dec("4000.00"));
    assert_eq!(
        summary.bitride_operating.partner_commission_usd_equiv,
        dec("8.00")
    );
    assert_eq!(summary.bitride_operating.maintenance_usd_equiv, dec("10.00"));
    assert_eq!(summary.bitride_operating.net_operating_usd, dec("172.00"));

    // Bitride Capital: 2000 - 1500 - 100 = 400.00
    assert_eq!(
        summary.bitride_capital.moto_purchases_usd_equiv,
        dec("1500.00")
    );
    assert_eq!(
        summary.bitride_capital.moto_sales_usd_equiv,
        dec("2000.00")
    );
    assert_eq!(
        summary.bitride_capital.investments_usd_equiv,
        dec("100.00")
    );
    assert_eq!(summary.bitride_capital.net_capital_usd, dec("400.00"));

    // Forte Envios
    assert_eq!(summary.forte_envios.delivered_usd, dec("100.00"));
    assert_eq!(summary.forte_envios.delivered_cup, dec("25000.00"));
    assert_eq!(summary.forte_envios.delivered_total_usd_equiv, dec("150.00"));
    assert_eq!(summary.forte_envios.delivery_fees_usd_equiv, dec("5.00"));
    assert_eq!(summary.forte_envios.external_commission_usd, dec("14.00"));
    assert_eq!(summary.forte_envios.remittances_count, 2);
    assert_eq!(summary.forte_envios.missing_proof_count, 1);

    // Treasury & Swaps
    assert_eq!(summary.treasury.funding_usd_equiv, dec("500.00"));
    assert_eq!(summary.treasury.swaps_count, 1);
    assert_eq!(summary.treasury.swaps_volume_usd_equiv, dec("200.00"));
    assert_eq!(summary.treasury.fx_pnl_usd, dec("4.00"));

    // Partner Earnings: 8.00 + 5.00 = 13.00
    assert_eq!(
        summary.partner_earnings.bitride_commission_usd_equiv,
        dec("8.00")
    );
    assert_eq!(
        summary.partner_earnings.forte_delivery_fees_usd_equiv,
        dec("5.00")
    );
    assert_eq!(summary.partner_earnings.total_usd_equiv, dec("13.00"));

    // 6. Verify GET /api/stats/timeseries?bucket=day
    let (st, val) = send_json(
        &h.app,
        Method::GET,
        &format!("/api/stats/timeseries?from={from_iso}&to={to_iso}&bucket=day"),
        &h.partner_token,
        None,
    )
    .await;
    assert_eq!(st, StatusCode::OK, "timeseries failed: {val}");
    let ts: StatsTimeseriesResponse = parse_dto(val);
    assert_eq!(ts.bucket, TimeBucket::Day);

    // Day 1: Bitride income = 40.00; Bitride expense = 8 + 10 + 1500 = 1518.00; Forte = 100.00; Funding = 500.00; PnL = 0
    let p1_start = Utc.from_utc_datetime(&d1_date.and_hms_opt(0, 0, 0).unwrap());
    let p1 = ts
        .points
        .iter()
        .find(|p| p.period_start == p1_start)
        .expect("day 1 point");
    assert_eq!(p1.bitride_income_usd, dec("40.00"));
    assert_eq!(p1.bitride_expense_usd, dec("1518.00"));
    assert_eq!(p1.forte_volume_usd, dec("100.00"));
    assert_eq!(p1.funding_usd, dec("500.00"));
    assert_eq!(p1.fx_pnl_usd, dec("0.00"));

    // Day 2: Bitride income = 120 + 2000 = 2120.00; Bitride expense = 100.00; Forte = 50.00; Funding = 0; PnL = 4.00
    // Note: DamageCharge is recorded with effective_at = Utc::now() (today) during settle_deposit, so Day 2 has 120 + 2000 = 2120.00
    let p2_start = Utc.from_utc_datetime(&d2_date.and_hms_opt(0, 0, 0).unwrap());
    let p2 = ts
        .points
        .iter()
        .find(|p| p.period_start == p2_start)
        .expect("day 2 point");
    assert_eq!(p2.bitride_income_usd, dec("2120.00"));
    assert_eq!(p2.bitride_expense_usd, dec("100.00"));
    assert_eq!(p2.forte_volume_usd, dec("50.00"));
    assert_eq!(p2.funding_usd, dec("0.00"));
    assert_eq!(p2.fx_pnl_usd, dec("4.00"));

    // 7. Verify GET /api/exports/excel
    let (st_xlsx, ct_xlsx, xlsx_bytes) = send_raw(
        &h.app,
        Method::GET,
        &format!("/api/exports/excel?from={from_iso}&to={to_iso}"),
        Some(&h.admin_token),
    )
    .await;
    assert_eq!(st_xlsx, StatusCode::OK);
    assert_eq!(
        ct_xlsx.as_deref(),
        Some("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
    );
    assert!(
        xlsx_bytes.starts_with(b"PK\x03\x04"),
        "excel response must start with ZIP magic bytes PK\\x03\\x04"
    );

    // 8. Verify GET /api/exports/pdf
    let (st_pdf, ct_pdf, pdf_bytes) = send_raw(
        &h.app,
        Method::GET,
        &format!("/api/exports/pdf?from={from_iso}&to={to_iso}"),
        Some(&h.partner_token),
    )
    .await;
    assert_eq!(st_pdf, StatusCode::OK);
    assert_eq!(ct_pdf.as_deref(), Some("application/pdf"));
    assert!(
        pdf_bytes.starts_with(b"%PDF-"),
        "pdf response must start with %PDF-"
    );

    let _ = tokio::fs::remove_dir_all(&h.uploads_dir).await;
}
