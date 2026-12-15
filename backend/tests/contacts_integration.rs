use axum::{
    body::{to_bytes, Body},
    http::{header, Method, Request, StatusCode},
    Router,
};
use contabilidad_backend::{
    auth::{generate_access_token, hash_password, UserPublic, UserRole},
    build_router,
    config::Config,
    contacts::{ClientDto, ClientListResponse, RecipientDto},
    fx::FxService,
    notifications::{NoopPushNotifier, NotificationService},
    operations::models::{OpType, OperationDetailDto, OperationDto},
    AppState,
};
use serde::de::DeserializeOwned;
use serde_json::{json, Value};
use sqlx::postgres::PgPoolOptions;
use std::{path::PathBuf, sync::Arc};
use tokio::sync::Mutex;
use tower::ServiceExt;
use uuid::Uuid;

static TEST_DB_LOCK: Mutex<()> = Mutex::const_new(());

struct TestHarness {
    app: Router,
    admin_token: String,
    partner_token: String,
}

async fn setup_test_harness() -> TestHarness {
    dotenvy::dotenv().ok();
    let database_url = std::env::var("DATABASE_URL")
        .expect("DATABASE_URL must be set to run contacts_integration tests");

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
        "TRUNCATE recipients, clients, operation_legs, audit_events, operation_comments,
                  attachments, notifications, operations, refresh_tokens, device_tokens,
                  fx_rates, users
         RESTART IDENTITY CASCADE",
    )
    .execute(&pool)
    .await
    .expect("truncate test tables");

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

    let uploads_dir = PathBuf::from("/tmp/contabilidad-contacts-test-uploads");
    let _ = std::fs::remove_dir_all(&uploads_dir);

    let config = Arc::new(Config {
        database_url,
        bind_addr: "127.0.0.1:0".into(),
        jwt_secret: jwt_secret.into(),
        uploads_dir,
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
    }
}

async fn send_json(
    app: &Router,
    method: Method,
    uri: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let mut builder = Request::builder().method(method).uri(uri);
    if let Some(tok) = token {
        builder = builder.header(header::AUTHORIZATION, format!("Bearer {tok}"));
    }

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

fn parse<T: DeserializeOwned>(val: Value) -> T {
    serde_json::from_value(val).expect("deserialize response")
}

#[tokio::test]
async fn contacts_crud_search_and_remittance_metadata() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // 1. Auth required
    let (status, _) = send_json(&h.app, Method::GET, "/api/clients", None, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    // 2. Create clients (partner & admin both allowed) + validation
    let (status, _) = send_json(
        &h.app,
        Method::POST,
        "/api/clients",
        Some(&h.partner_token),
        Some(json!({ "name": "   ", "phone": "+13055550000" })),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    let (status, c1_val) = send_json(
        &h.app,
        Method::POST,
        "/api/clients",
        Some(&h.admin_token),
        Some(json!({
            "name": "Carlos Méndez",
            "phone": "+1 305 555 0101",
            "notes": "Cliente frecuente Miami",
            "avatar_emoji": "🧑🏻"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let c1: ClientDto = parse(c1_val);
    assert_eq!(c1.name, "Carlos Méndez");
    assert_eq!(c1.phone, "+1 305 555 0101");
    assert_eq!(c1.notes.as_deref(), Some("Cliente frecuente Miami"));
    assert_eq!(c1.avatar_emoji.as_deref(), Some("🧑🏻"));
    assert!(c1.recipients.is_empty());

    let (status, c2_val) = send_json(
        &h.app,
        Method::POST,
        "/api/clients",
        Some(&h.partner_token),
        Some(json!({
            "name": "ana López",
            "phone": "+34 600 123 456"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let c2: ClientDto = parse(c2_val);

    // 3. Create recipients under Carlos Méndez
    let (status, r1_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/clients/{}/recipients", c1.id),
        Some(&h.admin_token),
        Some(json!({
            "name": "María Pérez",
            "phone": "+53 5234 5678",
            "municipality": "Playa",
            "address": "Calle 42 #1905 e/ 19 y 21",
            "notes": "Portón azul",
            "avatar_emoji": "👩🏽",
            "id_card": "89041512345"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let r1: RecipientDto = parse(r1_val);
    assert_eq!(r1.client_id, c1.id);
    assert_eq!(r1.municipality, "Playa");
    assert_eq!(r1.address, "Calle 42 #1905 e/ 19 y 21");
    assert_eq!(r1.avatar_emoji.as_deref(), Some("👩🏽"));
    assert_eq!(r1.id_card.as_deref(), Some("89041512345"));

    let (status, r2_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/clients/{}/recipients", c1.id),
        Some(&h.admin_token),
        Some(json!({
            "name": "Alberto Gómez",
            "municipality": "Cerro",
            "address": "Calzada del Cerro #412"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let r2: RecipientDto = parse(r2_val);

    // 4. List all clients ordered alphabetically ("ana López" before "Carlos Méndez")
    //    and recipients ordered alphabetically ("Alberto Gómez" before "María Pérez")
    let (status, list_val) =
        send_json(&h.app, Method::GET, "/api/clients", Some(&h.partner_token), None).await;
    assert_eq!(status, StatusCode::OK);
    let list: ClientListResponse = parse(list_val);
    assert_eq!(list.items.len(), 2);
    assert_eq!(list.items[0].id, c2.id);
    assert_eq!(list.items[1].id, c1.id);
    assert_eq!(list.items[1].recipients.len(), 2);
    assert_eq!(list.items[1].avatar_emoji.as_deref(), Some("🧑🏻"));
    assert_eq!(list.items[1].recipients[0].id, r2.id);
    assert_eq!(list.items[1].recipients[1].id, r1.id);
    assert_eq!(list.items[1].recipients[1].avatar_emoji.as_deref(), Some("👩🏽"));
    assert_eq!(list.items[1].recipients[1].id_card.as_deref(), Some("89041512345"));

    // 5. Search q by client phone, recipient name, recipient address, and recipient id_card
    let (status, q_phone) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=600%20123",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_phone: ClientListResponse = parse(q_phone);
    assert_eq!(q_phone.items.len(), 1);
    assert_eq!(q_phone.items[0].id, c2.id);

    let (status, q_rec) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=Port%C3%B3n",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_rec: ClientListResponse = parse(q_rec);
    assert!(q_rec.items.is_empty());

    let (status, q_addr) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=Calle%2042",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_addr: ClientListResponse = parse(q_addr);
    assert_eq!(q_addr.items.len(), 1);
    assert_eq!(q_addr.items[0].id, c1.id);

    let (status, q_rec_name) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=Alberto",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_rec_name: ClientListResponse = parse(q_rec_name);
    assert_eq!(q_rec_name.items.len(), 1);
    assert_eq!(q_rec_name.items[0].id, c1.id);

    let (status, q_id_card) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=890415123",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_id_card: ClientListResponse = parse(q_id_card);
    assert_eq!(q_id_card.items.len(), 1);
    assert_eq!(q_id_card.items[0].id, c1.id);

    // 6. PATCH client & recipient
    let (status, c1_upd_val) = send_json(
        &h.app,
        Method::PATCH,
        &format!("/api/clients/{}", c1.id),
        Some(&h.admin_token),
        Some(json!({
            "phone": "+1 305 555 9999",
            "notes": "",
            "avatar_emoji": "👨🏻‍💼"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let c1_upd: ClientDto = parse(c1_upd_val);
    assert_eq!(c1_upd.name, "Carlos Méndez");
    assert_eq!(c1_upd.phone, "+1 305 555 9999");
    assert!(c1_upd.notes.is_none());
    assert_eq!(c1_upd.avatar_emoji.as_deref(), Some("👨🏻‍💼"));
    assert!(c1_upd.updated_at >= c1.updated_at);
    assert_eq!(c1_upd.recipients.len(), 2);

    let (status, r1_upd_val) = send_json(
        &h.app,
        Method::PATCH,
        &format!("/api/recipients/{}", r1.id),
        Some(&h.partner_token),
        Some(json!({
            "address": "Calle 42 #1907",
            "notes": "Timbre blanco",
            "avatar_emoji": "👩🏽‍🦱",
            "id_card": "89041599999"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let r1_upd: RecipientDto = parse(r1_upd_val);
    assert_eq!(r1_upd.address, "Calle 42 #1907");
    assert_eq!(r1_upd.notes.as_deref(), Some("Timbre blanco"));
    assert_eq!(r1_upd.avatar_emoji.as_deref(), Some("👩🏽‍🦱"));
    assert_eq!(r1_upd.id_card.as_deref(), Some("89041599999"));

    // Search by updated id_card works and old id_card no longer matches
    let (status, q_new_ci) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=890415999",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_new_ci: ClientListResponse = parse(q_new_ci);
    assert_eq!(q_new_ci.items.len(), 1);
    assert_eq!(q_new_ci.items[0].id, c1.id);

    let (status, q_old_ci) = send_json(
        &h.app,
        Method::GET,
        "/api/clients?q=89041512345",
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let q_old_ci: ClientListResponse = parse(q_old_ci);
    assert!(q_old_ci.items.is_empty());

    // 7. Create remittance with client + recipient metadata + delivery_fee
    let (status, rem_val) = send_json(
        &h.app,
        Method::POST,
        "/api/operations",
        Some(&h.admin_token),
        Some(json!({
            "op_type": "remittance",
            "account_code": "usd_cash",
            "amount": "200.00",
            "municipality": "Playa",
            "recipient": r1_upd.name,
            "client_id": c1_upd.id,
            "client_name": c1_upd.name,
            "client_phone": c1_upd.phone,
            "recipient_id": r1_upd.id,
            "delivery_address": r1_upd.address,
            "delivery_notes": r1_upd.notes,
            "delivery_fee": {
                "enabled": true,
                "account_code": "usd_cash",
                "amount": "5.00"
            }
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let rem: OperationDto = parse(rem_val);
    assert_eq!(rem.metadata["client_id"], json!(c1_upd.id.to_string()));
    assert_eq!(rem.metadata["client_name"], json!("Carlos Méndez"));
    assert_eq!(rem.metadata["client_phone"], json!("+1 305 555 9999"));
    assert_eq!(rem.metadata["recipient_id"], json!(r1_upd.id.to_string()));
    assert_eq!(rem.metadata["recipient"], json!("María Pérez"));
    assert_eq!(rem.metadata["municipality"], json!("Playa"));
    assert_eq!(rem.metadata["delivery_address"], json!("Calle 42 #1907"));
    assert_eq!(rem.metadata["delivery_notes"], json!("Timbre blanco"));

    // Verify child delivery fee operation description does not contain "Partner"
    let (status, detail_val) = send_json(
        &h.app,
        Method::GET,
        &format!("/api/operations/{}", rem.id),
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let detail: OperationDetailDto = parse(detail_val);
    assert_eq!(detail.children.len(), 1);
    assert_eq!(detail.children[0].op_type, OpType::PartnerDeliveryFee);
    assert_eq!(detail.children[0].description, "Mensajería · Playa");
    assert!(!detail.children[0].description.contains("Partner"));

    // 8. DELETE recipient & DELETE client (cascade)
    let (status, _) = send_json(
        &h.app,
        Method::DELETE,
        &format!("/api/recipients/{}", r2.id),
        Some(&h.partner_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (status, _) = send_json(
        &h.app,
        Method::DELETE,
        &format!("/api/recipients/{}", r2.id),
        Some(&h.partner_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let (status, _) = send_json(
        &h.app,
        Method::DELETE,
        &format!("/api/clients/{}", c1.id),
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    // Deleting remaining recipient of c1 should now return 404 due to ON DELETE CASCADE
    let (status, _) = send_json(
        &h.app,
        Method::DELETE,
        &format!("/api/recipients/{}", r1.id),
        Some(&h.admin_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

fn make_test_image(width: u32, height: u32, format: image::ImageFormat) -> Vec<u8> {
    let mut img = image::RgbaImage::new(width, height);
    for (x, y, pixel) in img.enumerate_pixels_mut() {
        *pixel = image::Rgba([(x % 256) as u8, (y % 256) as u8, 128, 255]);
    }
    let mut buf = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(img)
        .write_to(&mut buf, format)
        .expect("encode test image");
    buf.into_inner()
}

fn build_avatar_multipart(
    boundary: &str,
    field_name: &str,
    filename: &str,
    file_mime: &str,
    file_bytes: &[u8],
) -> Vec<u8> {
    let mut body = Vec::new();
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

async fn upload_avatar_raw(
    app: &Router,
    uri: &str,
    token: Option<&str>,
    filename: &str,
    mime: &str,
    bytes: &[u8],
) -> (StatusCode, Value) {
    let boundary = "----ContabilidadAvatarBoundary9911";
    let payload = build_avatar_multipart(boundary, "file", filename, mime, bytes);

    let mut builder = Request::builder().method(Method::POST).uri(uri);
    if let Some(tok) = token {
        builder = builder.header(header::AUTHORIZATION, format!("Bearer {tok}"));
    }
    let req = builder
        .header(
            header::CONTENT_TYPE,
            format!("multipart/form-data; boundary={boundary}"),
        )
        .body(Body::from(payload))
        .unwrap();

    let resp = app.clone().oneshot(req).await.expect("upload oneshot");
    let status = resp.status();
    let resp_bytes = to_bytes(resp.into_body(), 2 * 1024 * 1024)
        .await
        .expect("read body");
    let json_val: Value = if resp_bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&resp_bytes).unwrap_or_else(|e| {
            panic!(
                "invalid json response ({status}): {e}; raw={}",
                String::from_utf8_lossy(&resp_bytes)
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
    let resp = app.clone().oneshot(req).await.expect("raw oneshot");
    let status = resp.status();
    let content_type = resp
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned);
    let bytes = to_bytes(resp.into_body(), 4 * 1024 * 1024)
        .await
        .expect("read raw body")
        .to_vec();
    (status, content_type, bytes)
}

#[tokio::test]
async fn contacts_avatar_upload_download_and_delete() {
    let _guard = TEST_DB_LOCK.lock().await;
    let h = setup_test_harness().await;

    // Create a client and a recipient
    let (status, client_val) = send_json(
        &h.app,
        Method::POST,
        "/api/clients",
        Some(&h.admin_token),
        Some(json!({
            "name": "Elena Díaz",
            "phone": "+1 305 555 2233"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let client: ClientDto = parse(client_val);
    assert!(!client.has_avatar);

    let (status, rec_val) = send_json(
        &h.app,
        Method::POST,
        &format!("/api/clients/{}/recipients", client.id),
        Some(&h.admin_token),
        Some(json!({
            "name": "Luis Torres",
            "municipality": "Vedado",
            "address": "Calle 23 #501"
        })),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let recipient: RecipientDto = parse(rec_val);
    assert!(!recipient.has_avatar);

    let client_avatar_uri = format!("/api/clients/{}/avatar", client.id);
    let rec_avatar_uri = format!("/api/recipients/{}/avatar", recipient.id);

    // 1. Auth required & 404 when no avatar exists
    let (st, _, _) = send_raw(&h.app, Method::GET, &client_avatar_uri, None).await;
    assert_eq!(st, StatusCode::UNAUTHORIZED);

    let (st, _, _) = send_raw(&h.app, Method::GET, &client_avatar_uri, Some(&h.admin_token)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);

    let (st, _, _) = send_raw(&h.app, Method::GET, &rec_avatar_uri, Some(&h.partner_token)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);

    // 2. Reject unsupported MIME type and oversized (>20MB) upload
    let (st, _) = upload_avatar_raw(
        &h.app,
        &client_avatar_uri,
        Some(&h.admin_token),
        "doc.pdf",
        "application/pdf",
        b"%PDF-1.4",
    )
    .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);

    let oversized = vec![0xFFu8; 20 * 1024 * 1024 + 1];
    let (st, _) = upload_avatar_raw(
        &h.app,
        &client_avatar_uri,
        Some(&h.admin_token),
        "big.jpg",
        "image/jpeg",
        &oversized,
    )
    .await;
    assert_eq!(st, StatusCode::BAD_REQUEST);

    // 3. Upload PNG avatar for client (compressed & resized to <= 512px JPEG)
    let png_bytes = make_test_image(800, 600, image::ImageFormat::Png);
    let (st, uploaded_client_val) = upload_avatar_raw(
        &h.app,
        &client_avatar_uri,
        Some(&h.admin_token),
        "avatar.png",
        "image/png",
        &png_bytes,
    )
    .await;
    assert_eq!(st, StatusCode::OK, "client avatar upload failed: {uploaded_client_val}");
    let uploaded_client: ClientDto = parse(uploaded_client_val);
    assert!(uploaded_client.has_avatar);

    let client_jpg_disk = PathBuf::from("/tmp/contabilidad-contacts-test-uploads")
        .join(format!("avatars/clients/{}.jpg", client.id));
    assert!(client_jpg_disk.exists());

    // 4. Download client avatar -> always compressed image/jpeg
    let (st, ct, body) =
        send_raw(&h.app, Method::GET, &client_avatar_uri, Some(&h.partner_token)).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(ct.as_deref(), Some("image/jpeg"));
    let decoded_client = image::load_from_memory(&body).expect("valid compressed jpeg");
    assert!(decoded_client.width() <= 512 && decoded_client.height() <= 512);
    assert_eq!(decoded_client.width(), 512);
    assert_eq!(decoded_client.height(), 384);

    // 5. Replace client avatar with JPEG (even with generic octet-stream MIME)
    let jpg_bytes = make_test_image(200, 200, image::ImageFormat::Jpeg);
    let (st, replaced_client_val) = upload_avatar_raw(
        &h.app,
        &client_avatar_uri,
        Some(&h.partner_token),
        "blob",
        "application/octet-stream",
        &jpg_bytes,
    )
    .await;
    assert_eq!(st, StatusCode::OK);
    let replaced_client: ClientDto = parse(replaced_client_val);
    assert!(replaced_client.has_avatar);
    assert!(client_jpg_disk.exists());

    let (st, ct, body) =
        send_raw(&h.app, Method::GET, &client_avatar_uri, Some(&h.admin_token)).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(ct.as_deref(), Some("image/jpeg"));
    let decoded_replaced = image::load_from_memory(&body).expect("valid compressed jpeg");
    assert_eq!(decoded_replaced.width(), 200);
    assert_eq!(decoded_replaced.height(), 200);

    // 6. Upload & download WebP avatar for recipient -> stored and served as image/jpeg
    let webp_bytes = make_test_image(640, 640, image::ImageFormat::WebP);
    let (st, uploaded_rec_val) = upload_avatar_raw(
        &h.app,
        &rec_avatar_uri,
        Some(&h.partner_token),
        "rec.webp",
        "image/webp",
        &webp_bytes,
    )
    .await;
    assert_eq!(st, StatusCode::OK, "recipient avatar upload failed: {uploaded_rec_val}");
    let uploaded_rec: RecipientDto = parse(uploaded_rec_val);
    assert!(uploaded_rec.has_avatar);

    let rec_disk = PathBuf::from("/tmp/contabilidad-contacts-test-uploads")
        .join(format!("avatars/recipients/{}.jpg", recipient.id));
    assert!(rec_disk.exists());

    let (st, ct, body) =
        send_raw(&h.app, Method::GET, &rec_avatar_uri, Some(&h.admin_token)).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(ct.as_deref(), Some("image/jpeg"));
    let decoded_rec = image::load_from_memory(&body).expect("valid compressed jpeg");
    assert_eq!(decoded_rec.width(), 512);
    assert_eq!(decoded_rec.height(), 512);

    // List clients reflects has_avatar = true for both
    let (st, list_val) =
        send_json(&h.app, Method::GET, "/api/clients", Some(&h.admin_token), None).await;
    assert_eq!(st, StatusCode::OK);
    let list: ClientListResponse = parse(list_val);
    assert_eq!(list.items.len(), 1);
    assert!(list.items[0].has_avatar);
    assert!(list.items[0].recipients[0].has_avatar);

    // 7. Delete client & recipient avatars
    let (st, _, _) =
        send_raw(&h.app, Method::DELETE, &client_avatar_uri, Some(&h.admin_token)).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    let (st, _, _) =
        send_raw(&h.app, Method::GET, &client_avatar_uri, Some(&h.admin_token)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);

    let (st, _, _) =
        send_raw(&h.app, Method::DELETE, &rec_avatar_uri, Some(&h.partner_token)).await;
    assert_eq!(st, StatusCode::NO_CONTENT);
    assert!(!rec_disk.exists());
    let (st, _, _) =
        send_raw(&h.app, Method::GET, &rec_avatar_uri, Some(&h.partner_token)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);

    // List clients reflects has_avatar = false for both
    let (st, list_val) =
        send_json(&h.app, Method::GET, "/api/clients", Some(&h.admin_token), None).await;
    assert_eq!(st, StatusCode::OK);
    let list: ClientListResponse = parse(list_val);
    assert!(!list.items[0].has_avatar);
    assert!(!list.items[0].recipients[0].has_avatar);
}
