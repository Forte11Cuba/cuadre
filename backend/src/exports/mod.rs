use axum::{
    extract::{Query, State},
    http::{header, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    Json,
};
use chrono::{DateTime, Utc};
use printpdf::{
    BuiltinFont, Color as PdfColor, IndirectFontRef, Mm, PdfDocument, PdfDocumentReference,
    PdfLayerReference, Rgb,
};
use rust_decimal::prelude::ToPrimitive;
use rust_decimal::Decimal;
use rust_xlsxwriter::{Color as XlsxColor, Format, FormatAlign, FormatBorder, Workbook, Worksheet};
use serde_json::Value;
use std::collections::{HashMap, VecDeque};
use uuid::Uuid;

use crate::{
    accounts::{AccountBalanceDto, AccountsBalancesResponse},
    auth::AuthUser,
    error::AppError,
    operations::models::{ListOperationsQuery, OpType},
    round_2dp,
    stats::{compute_summary, resolve_date_range, StatsSummaryResponse},
    AppState, CurrencyCode,
};

#[derive(Debug, Clone)]
struct PassbookEntry {
    effective_at: DateTime<Utc>,
    ref_label: String,
    concept: String,
    entrada: Option<Decimal>,
    salida: Option<Decimal>,
    running_balance: Decimal,
}

#[derive(Debug, Clone)]
struct AccountPassbook {
    account_code: String,
    account_name: String,
    currency: CurrencyCode,
    opening_balance: Decimal,
    total_in: Decimal,
    total_out: Decimal,
    closing_balance: Decimal,
    entries: Vec<PassbookEntry>,
}

#[derive(sqlx::FromRow)]
struct OpeningBalanceRow {
    account_id: Uuid,
    opening_balance: Decimal,
}

#[derive(sqlx::FromRow)]
struct PassbookLegRow {
    account_id: Uuid,
    folio: i64,
    remittance_number: Option<i64>,
    op_type: OpType,
    effective_at: DateTime<Utc>,
    description: String,
    comment: Option<String>,
    metadata: Value,
    amount: Decimal,
}

fn op_type_es(op_type: OpType) -> &'static str {
    match op_type {
        OpType::Remittance => "Remesa",
        OpType::PartnerDeliveryFee => "Mensajería",
        OpType::Funding => "Fondeo",
        OpType::MotoRentalMn => "Renta Semanal MN",
        OpType::PartnerCommission => "Pago % Admin. de negocio",
        OpType::MotoRentalForeign => "Alquiler Extranjeros",
        OpType::SecurityDeposit => "Depósito de garantía",
        OpType::DepositRefund => "Devolución de garantía",
        OpType::DamageCharge => "Cobro de seguro / daños",
        OpType::Swap => "Cambio entre cajas",
        OpType::Maintenance => "Mantenimiento",
        OpType::Investment => "Inversión",
        OpType::MotoPurchase => "Compra de moto",
        OpType::MotoSale => "Venta de moto",
        OpType::GenericIncome => "Ingreso genérico",
        OpType::GenericExpense => "Egreso genérico",
        OpType::Adjustment => "Ajuste / Reverso",
    }
}

fn currency_es(currency: CurrencyCode) -> &'static str {
    match currency {
        CurrencyCode::Usd => "USD",
        CurrencyCode::Cup => "CUP",
    }
}

fn sanitize_spanish_text(raw: &str) -> String {
    raw.replace("Mensajería Partner", "Mensajería")
        .replace("Mensajería Socio", "Mensajería")
        .replace("Pago % Partner", "Pago % Admin. de negocio")
        .replace("Pago % Socio", "Pago % Admin. de negocio")
        .replace("Pago % socio", "Pago % Admin. de negocio")
        .replace("Swap ", "Cambio ")
        .replace("Partner", "Admin. de negocio")
        .replace("partner", "admin. de negocio")
}

/// Normalize text so `printpdf` BuiltinFont (WinAnsi / CP1252) never panics or renders garbage.
pub fn sanitize_winansi(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '\u{0020}'..='\u{007E}' => out.push(ch),
            // Spanish & Latin-1 characters supported in WinAnsi
            'á' | 'é' | 'í' | 'ó' | 'ú' | 'ü' | 'ñ' | 'Á' | 'É' | 'Í' | 'Ó' | 'Ú' | 'Ü' | 'Ñ'
            | '¡' | '¿' | '°' | '·' | '€' | '—' | '–' => out.push(ch),
            '→' => out.push_str("->"),
            '←' => out.push_str("<-"),
            '•' => out.push('*'),
            '“' | '”' => out.push('"'),
            '‘' | '’' => out.push('\''),
            '…' => out.push_str("..."),
            '\n' | '\r' | '\t' => out.push(' '),
            _ => {
                let cp = ch as u32;
                if (0x00A0..=0x00FF).contains(&cp) {
                    out.push(ch);
                }
            }
        }
    }
    out
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    let count = s.chars().count();
    if count <= max_chars {
        return s.to_string();
    }
    if max_chars <= 3 {
        return s.chars().take(max_chars).collect();
    }
    let mut out: String = s.chars().take(max_chars - 3).collect();
    out.push_str("...");
    out
}

fn wrap_pdf_lines(text: &str, max_chars: usize, max_lines: usize) -> Vec<String> {
    if max_chars == 0 || max_lines == 0 {
        return Vec::new();
    }

    let mut words: VecDeque<&str> = text.split_whitespace().collect();
    if words.is_empty() {
        return vec![String::new()];
    }

    let mut lines: Vec<String> = Vec::with_capacity(max_lines);

    while !words.is_empty() && lines.len() < max_lines {
        if lines.len() + 1 == max_lines {
            let remaining = words.make_contiguous().join(" ");
            lines.push(truncate_chars(&remaining, max_chars));
            break;
        }

        let mut current = String::new();
        let mut current_len = 0usize;

        while let Some(&word) = words.front() {
            let word_len = word.chars().count();
            if current.is_empty() {
                if word_len <= max_chars {
                    current.push_str(word);
                    current_len = word_len;
                    words.pop_front();
                } else {
                    let split_byte = word
                        .char_indices()
                        .nth(max_chars)
                        .map(|(i, _)| i)
                        .unwrap_or(word.len());
                    current.push_str(&word[..split_byte]);
                    words.pop_front();
                    words.push_front(&word[split_byte..]);
                    break;
                }
            } else if current_len + 1 + word_len <= max_chars {
                current.push(' ');
                current.push_str(word);
                current_len += 1 + word_len;
                words.pop_front();
            } else {
                break;
            }
        }

        lines.push(current);
    }

    lines
}

fn format_ref_label(folio: i64, remittance_number: Option<i64>) -> String {
    match remittance_number {
        Some(n) => format!("REM-{n:04}"),
        None => format!("#{folio}"),
    }
}

fn format_passbook_concept(
    op_type: OpType,
    description: &str,
    comment: Option<&str>,
    metadata: &Value,
) -> String {
    let base = op_type_es(op_type);
    let desc = sanitize_spanish_text(description.trim());
    let mut main = if desc.is_empty() || desc.eq_ignore_ascii_case(base) {
        base.to_string()
    } else if desc.to_lowercase().starts_with(&base.to_lowercase()) {
        desc
    } else {
        format!("{base} — {desc}")
    };

    if let Some(recipient) = metadata
        .get("recipient")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        main.push_str(" · ");
        main.push_str(&sanitize_spanish_text(recipient));
    }

    if let Some(c) = comment.map(str::trim).filter(|s| !s.is_empty()) {
        let sanitized_comment = sanitize_spanish_text(c);
        if !main.contains(&sanitized_comment) {
            main.push_str(" (");
            main.push_str(&sanitized_comment);
            main.push(')');
        }
    }

    main
}

fn build_account_passbooks(
    accounts: &[AccountBalanceDto],
    opening_map: &HashMap<Uuid, Decimal>,
    leg_rows: Vec<PassbookLegRow>,
) -> Vec<AccountPassbook> {
    let mut legs_by_account: HashMap<Uuid, Vec<PassbookLegRow>> = HashMap::new();
    for row in leg_rows {
        legs_by_account
            .entry(row.account_id)
            .or_default()
            .push(row);
    }

    accounts
        .iter()
        .map(|acc| {
            let opening_balance =
                round_2dp(opening_map.get(&acc.id).copied().unwrap_or(Decimal::ZERO));
            let mut running = opening_balance;
            let mut total_in = Decimal::ZERO;
            let mut total_out = Decimal::ZERO;

            let rows = legs_by_account.remove(&acc.id).unwrap_or_default();
            let mut entries = Vec::with_capacity(rows.len());

            for row in rows {
                let amt = round_2dp(row.amount);
                let (entrada, salida) = if amt > Decimal::ZERO {
                    total_in += amt;
                    (Some(amt), None)
                } else {
                    let abs_amt = amt.abs();
                    total_out += abs_amt;
                    (None, Some(abs_amt))
                };
                running = round_2dp(running + amt);

                entries.push(PassbookEntry {
                    effective_at: row.effective_at,
                    ref_label: format_ref_label(row.folio, row.remittance_number),
                    concept: format_passbook_concept(
                        row.op_type,
                        &row.description,
                        row.comment.as_deref(),
                        &row.metadata,
                    ),
                    entrada,
                    salida,
                    running_balance: running,
                });
            }

            AccountPassbook {
                account_code: acc.code.clone(),
                account_name: acc.name.clone(),
                currency: acc.currency,
                opening_balance,
                total_in: round_2dp(total_in),
                total_out: round_2dp(total_out),
                closing_balance: running,
                entries,
            }
        })
        .collect()
}

async fn fetch_account_passbooks(
    state: &AppState,
    balances: &AccountsBalancesResponse,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<Vec<AccountPassbook>, AppError> {
    let opening_rows = sqlx::query_as::<_, OpeningBalanceRow>(
        "SELECT l.account_id,
                COALESCE(SUM(l.amount), 0)::NUMERIC(14,2) AS opening_balance
         FROM operation_legs l
         JOIN operations o ON o.id = l.operation_id
         WHERE o.status = 'completed'
           AND l.affects_balance = TRUE
           AND o.effective_at < $1
         GROUP BY l.account_id",
    )
    .bind(from)
    .fetch_all(&state.pool)
    .await?;

    let opening_map: HashMap<Uuid, Decimal> = opening_rows
        .into_iter()
        .map(|r| (r.account_id, r.opening_balance))
        .collect();

    let leg_rows = sqlx::query_as::<_, PassbookLegRow>(
        "SELECT l.account_id,
                o.folio,
                o.remittance_number,
                o.op_type,
                o.effective_at,
                o.description,
                o.comment,
                o.metadata,
                l.amount
         FROM operation_legs l
         JOIN operations o ON o.id = l.operation_id
         JOIN accounts a ON a.id = l.account_id
         WHERE a.is_active = TRUE
           AND o.status = 'completed'
           AND l.affects_balance = TRUE
           AND o.effective_at >= $1
           AND o.effective_at <= $2
         ORDER BY o.effective_at ASC, o.folio ASC, l.id ASC",
    )
    .bind(from)
    .bind(to)
    .fetch_all(&state.pool)
    .await?;

    Ok(build_account_passbooks(
        &balances.accounts,
        &opening_map,
        leg_rows,
    ))
}

fn excel_sheet_name_for_account(code: &str, fallback_name: &str) -> String {
    match code {
        "usd_cash" => "USD Efectivo".to_string(),
        "usd_clasica" => "USD Clasica".to_string(),
        "cup_cash" => "CUP Efectivo".to_string(),
        "cup_card" => "CUP Tarjeta".to_string(),
        _ => truncate_chars(fallback_name, 31),
    }
}

fn xlsx_err(err: rust_xlsxwriter::XlsxError) -> AppError {
    AppError::Internal(format!("Error generando archivo Excel: {err}"))
}

fn write_decimal_cell(
    ws: &mut Worksheet,
    row: u32,
    col: u16,
    value: Decimal,
    fmt: &Format,
) -> Result<(), AppError> {
    let rounded = round_2dp(value);
    match rounded.to_f64() {
        Some(num) => {
            ws.write_number_with_format(row, col, num, fmt)
                .map_err(xlsx_err)?;
        }
        None => {
            ws.write_string_with_format(row, col, rounded.to_string(), fmt)
                .map_err(xlsx_err)?;
        }
    }
    Ok(())
}

struct XlsxStyles {
    title: Format,
    section: Format,
    header: Format,
    text: Format,
    text_center: Format,
    number: Format,
    integer: Format,
    total_label: Format,
    total_label_center: Format,
    total_number: Format,
}

impl XlsxStyles {
    fn new() -> Self {
        let title = Format::new().set_bold().set_font_size(13);
        let section = Format::new()
            .set_bold()
            .set_background_color(XlsxColor::RGB(0xE2E8F0))
            .set_border(FormatBorder::Thin);
        let header = Format::new()
            .set_bold()
            .set_font_color(XlsxColor::RGB(0xFFFFFF))
            .set_background_color(XlsxColor::RGB(0x0F172A))
            .set_align(FormatAlign::Center)
            .set_border(FormatBorder::Thin);
        let text = Format::new()
            .set_align(FormatAlign::Left)
            .set_border(FormatBorder::Thin);
        let text_center = Format::new()
            .set_align(FormatAlign::Center)
            .set_border(FormatBorder::Thin);
        let number = Format::new()
            .set_num_format("#,##0.00")
            .set_align(FormatAlign::Right)
            .set_border(FormatBorder::Thin);
        let integer = Format::new()
            .set_num_format("#,##0")
            .set_align(FormatAlign::Right)
            .set_border(FormatBorder::Thin);
        let total_label = Format::new()
            .set_bold()
            .set_background_color(XlsxColor::RGB(0xF1F5F9))
            .set_border(FormatBorder::Thin);
        let total_label_center = Format::new()
            .set_bold()
            .set_align(FormatAlign::Center)
            .set_background_color(XlsxColor::RGB(0xF1F5F9))
            .set_border(FormatBorder::Thin);
        let total_number = Format::new()
            .set_bold()
            .set_num_format("#,##0.00")
            .set_align(FormatAlign::Right)
            .set_background_color(XlsxColor::RGB(0xF1F5F9))
            .set_border(FormatBorder::Thin);

        Self {
            title,
            section,
            header,
            text,
            text_center,
            number,
            integer,
            total_label,
            total_label_center,
            total_number,
        }
    }
}

fn write_metric_row(
    ws: &mut Worksheet,
    row: u32,
    label: &str,
    value: Decimal,
    is_total: bool,
    styles: &XlsxStyles,
) -> Result<(), AppError> {
    let (lbl_fmt, val_fmt) = if is_total {
        (&styles.total_label, &styles.total_number)
    } else {
        (&styles.text, &styles.number)
    };
    ws.write_string_with_format(row, 0, label, lbl_fmt)
        .map_err(xlsx_err)?;
    write_decimal_cell(ws, row, 1, value, val_fmt)?;
    Ok(())
}

fn write_count_row(
    ws: &mut Worksheet,
    row: u32,
    label: &str,
    count: i64,
    styles: &XlsxStyles,
) -> Result<(), AppError> {
    ws.write_string_with_format(row, 0, label, &styles.text)
        .map_err(xlsx_err)?;
    ws.write_number_with_format(row, 1, count as f64, &styles.integer)
        .map_err(xlsx_err)?;
    Ok(())
}

fn write_passbook_sheet(
    workbook: &mut Workbook,
    passbook: &AccountPassbook,
    summary: &StatsSummaryResponse,
    period_label: &str,
    styles: &XlsxStyles,
) -> Result<(), AppError> {
    let sheet_name = excel_sheet_name_for_account(&passbook.account_code, &passbook.account_name);
    let ws = workbook.add_worksheet();
    ws.set_name(&sheet_name).map_err(xlsx_err)?;
    ws.set_freeze_panes(3, 0).map_err(xlsx_err)?;

    ws.write_string_with_format(
        0,
        0,
        format!(
            "Libreta de Caja — {} ({})",
            passbook.account_name,
            currency_es(passbook.currency)
        ),
        &styles.title,
    )
    .map_err(xlsx_err)?;
    ws.write_string(1, 0, period_label).map_err(xlsx_err)?;

    let headers = [
        "Fecha",
        "Ref",
        "Concepto / Detalle",
        "Entrada",
        "Salida",
        "Saldo",
    ];
    for (col, h) in headers.iter().enumerate() {
        ws.write_string_with_format(2, col as u16, *h, &styles.header)
            .map_err(xlsx_err)?;
    }

    let widths = [19.0, 14.0, 48.0, 16.0, 16.0, 18.0];
    for (col, w) in widths.iter().enumerate() {
        ws.set_column_width(col as u16, *w).map_err(xlsx_err)?;
    }

    // Fila de Saldo anterior
    let mut row: u32 = 3;
    ws.write_string_with_format(
        row,
        0,
        summary.from.format("%Y-%m-%d").to_string(),
        &styles.total_label_center,
    )
    .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 1, "-", &styles.total_label_center)
        .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 2, "Saldo anterior", &styles.total_label)
        .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 3, "", &styles.total_number)
        .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 4, "", &styles.total_number)
        .map_err(xlsx_err)?;
    write_decimal_cell(ws, row, 5, passbook.opening_balance, &styles.total_number)?;
    row += 1;

    // Movimientos cronológicos del período
    for entry in &passbook.entries {
        ws.write_string_with_format(
            row,
            0,
            entry.effective_at.format("%Y-%m-%d %H:%M").to_string(),
            &styles.text_center,
        )
        .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, &entry.ref_label, &styles.text_center)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 2, &entry.concept, &styles.text)
            .map_err(xlsx_err)?;

        match entry.entrada {
            Some(val) => write_decimal_cell(ws, row, 3, val, &styles.number)?,
            None => {
                ws.write_string_with_format(row, 3, "", &styles.number)
                    .map_err(xlsx_err)?;
            }
        }
        match entry.salida {
            Some(val) => write_decimal_cell(ws, row, 4, val, &styles.number)?,
            None => {
                ws.write_string_with_format(row, 4, "", &styles.number)
                    .map_err(xlsx_err)?;
            }
        }
        write_decimal_cell(ws, row, 5, entry.running_balance, &styles.number)?;
        row += 1;
    }

    // Fila final: Saldo final del período
    ws.write_string_with_format(
        row,
        0,
        summary.to.format("%Y-%m-%d").to_string(),
        &styles.total_label_center,
    )
    .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 1, "-", &styles.total_label_center)
        .map_err(xlsx_err)?;
    ws.write_string_with_format(row, 2, "Saldo final del período", &styles.total_label)
        .map_err(xlsx_err)?;
    write_decimal_cell(ws, row, 3, passbook.total_in, &styles.total_number)?;
    write_decimal_cell(ws, row, 4, passbook.total_out, &styles.total_number)?;
    write_decimal_cell(ws, row, 5, passbook.closing_balance, &styles.total_number)?;

    Ok(())
}

fn build_excel_bytes(
    balances: &AccountsBalancesResponse,
    summary: &StatsSummaryResponse,
    passbooks: &[AccountPassbook],
) -> Result<Vec<u8>, AppError> {
    let mut workbook = Workbook::new();
    let styles = XlsxStyles::new();
    let period_label = format!(
        "Período: {} al {} (UTC) · Tasa ref. Yadio: {} CUP/USD",
        summary.from.format("%Y-%m-%d"),
        summary.to.format("%Y-%m-%d"),
        round_2dp(balances.fx_rate.cup_per_usd)
    );

    // ---------------------------------------------------------
    // Hoja 1: Resumen Cajas
    // ---------------------------------------------------------
    {
        let ws = workbook.add_worksheet();
        ws.set_name("Resumen Cajas").map_err(xlsx_err)?;
        ws.set_freeze_panes(3, 0).map_err(xlsx_err)?;

        ws.write_string_with_format(
            0,
            0,
            "Resumen de Cajas — Bitride & Forte Envíos",
            &styles.title,
        )
        .map_err(xlsx_err)?;
        ws.write_string(1, 0, &period_label).map_err(xlsx_err)?;

        let headers = [
            "Caja",
            "Moneda",
            "Saldo Físico",
            "Retenido",
            "Por Recibir",
            "Por Entregar",
            "Disponible",
            "Proyectado",
        ];
        for (col, h) in headers.iter().enumerate() {
            ws.write_string_with_format(2, col as u16, *h, &styles.header)
                .map_err(xlsx_err)?;
        }

        let widths = [24.0, 10.0, 16.0, 16.0, 16.0, 16.0, 16.0, 16.0];
        for (col, w) in widths.iter().enumerate() {
            ws.set_column_width(col as u16, *w).map_err(xlsx_err)?;
        }

        let mut row: u32 = 3;
        for acc in &balances.accounts {
            ws.write_string_with_format(row, 0, &acc.name, &styles.text)
                .map_err(xlsx_err)?;
            ws.write_string_with_format(row, 1, currency_es(acc.currency), &styles.text_center)
                .map_err(xlsx_err)?;
            write_decimal_cell(ws, row, 2, acc.physical_balance, &styles.number)?;
            write_decimal_cell(ws, row, 3, acc.held_balance, &styles.number)?;
            write_decimal_cell(ws, row, 4, acc.floating_in, &styles.number)?;
            write_decimal_cell(ws, row, 5, acc.floating_out, &styles.number)?;
            write_decimal_cell(ws, row, 6, acc.available_balance, &styles.number)?;
            write_decimal_cell(ws, row, 7, acc.projected_balance, &styles.number)?;
            row += 1;
        }

        row += 1;
        ws.write_string_with_format(row, 0, "Totales Equivalentes en USD", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "USD", &styles.section)
            .map_err(xlsx_err)?;
        write_decimal_cell(
            ws,
            row,
            2,
            balances.totals_usd_equiv.physical_usd,
            &styles.total_number,
        )?;
        write_decimal_cell(
            ws,
            row,
            3,
            balances.totals_usd_equiv.held_usd,
            &styles.total_number,
        )?;
        ws.write_string_with_format(row, 4, "-", &styles.total_label)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 5, "-", &styles.total_label)
            .map_err(xlsx_err)?;
        write_decimal_cell(
            ws,
            row,
            6,
            balances.totals_usd_equiv.available_usd,
            &styles.total_number,
        )?;
        write_decimal_cell(
            ws,
            row,
            7,
            balances.totals_usd_equiv.projected_usd,
            &styles.total_number,
        )?;
    }

    // ---------------------------------------------------------
    // Hojas 2-5: 1 hoja estilo libreta por cada caja activa
    // ---------------------------------------------------------
    for passbook in passbooks {
        write_passbook_sheet(&mut workbook, passbook, summary, &period_label, &styles)?;
    }

    // ---------------------------------------------------------
    // Hoja 6: Resumen Negocios
    // ---------------------------------------------------------
    {
        let ws = workbook.add_worksheet();
        ws.set_name("Resumen Negocios").map_err(xlsx_err)?;
        ws.set_column_width(0, 48.0).map_err(xlsx_err)?;
        ws.set_column_width(1, 22.0).map_err(xlsx_err)?;

        ws.write_string_with_format(
            0,
            0,
            "Resumen de Negocios — Bitride, Forte Envíos & Tesorería",
            &styles.title,
        )
        .map_err(xlsx_err)?;
        ws.write_string(1, 0, &period_label).map_err(xlsx_err)?;

        ws.write_string_with_format(3, 0, "Concepto", &styles.header)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(3, 1, "Monto", &styles.header)
            .map_err(xlsx_err)?;

        let mut row: u32 = 4;

        // 1. Bitride Operación
        ws.write_string_with_format(row, 0, "Bitride — Operación Diaria", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "Valor", &styles.section)
            .map_err(xlsx_err)?;
        row += 1;

        let op_stats = &summary.bitride_operating;
        write_metric_row(ws, row, "Rentas semanales MN (CUP)", op_stats.rentals_mn_cup, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Rentas semanales MN (Equiv. USD)", op_stats.rentals_mn_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Alquiler a extranjeros (USD)", op_stats.rentals_foreign_usd, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Cobros de seguro / daños (USD)", op_stats.damage_charges_usd, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Ingresos genéricos Bitride (Equiv. USD)", op_stats.generic_income_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Pago % Admin. de negocio (CUP)", op_stats.partner_commission_cup, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Pago % Admin. de negocio (Equiv. USD)", op_stats.partner_commission_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Mantenimiento y gastos operativos (Equiv. USD)", op_stats.maintenance_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Egresos genéricos Bitride (Equiv. USD)", op_stats.generic_expense_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Utilidad Operativa Neta (USD)", op_stats.net_operating_usd, true, &styles)?;
        row += 2;

        // 2. Bitride Capital
        ws.write_string_with_format(row, 0, "Bitride — Capital y Flota", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "Valor", &styles.section)
            .map_err(xlsx_err)?;
        row += 1;

        let cap = &summary.bitride_capital;
        write_metric_row(ws, row, "Compras de motos (Equiv. USD)", cap.moto_purchases_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Ventas de motos (Equiv. USD)", cap.moto_sales_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Inversiones de capital (Equiv. USD)", cap.investments_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Flujo Neto de Capital (USD)", cap.net_capital_usd, true, &styles)?;
        row += 2;

        // 3. Forte Envíos
        ws.write_string_with_format(row, 0, "Forte Envíos — Remesas del Período", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "Valor", &styles.section)
            .map_err(xlsx_err)?;
        row += 1;

        let fe = &summary.forte_envios;
        write_count_row(ws, row, "Cantidad de remesas completadas", fe.remittances_count, &styles)?;
        row += 1;
        write_count_row(ws, row, "Remesas sin comprobante (foto)", fe.missing_proof_count, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Volumen entregado en USD", fe.delivered_usd, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Volumen entregado en CUP", fe.delivered_cup, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Volumen total entregado (Equiv. USD)", fe.delivered_total_usd_equiv, true, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Mensajería pagada (Equiv. USD)", fe.delivery_fees_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Comisión externa informativa (USD)", fe.external_commission_usd, false, &styles)?;
        row += 2;

        // 4. Fondeos y Cambios
        ws.write_string_with_format(row, 0, "Fondeos y Cambios", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "Valor", &styles.section)
            .map_err(xlsx_err)?;
        row += 1;

        let tr = &summary.treasury;
        write_metric_row(ws, row, "Fondeos recibidos del exterior (Equiv. USD)", tr.funding_usd_equiv, false, &styles)?;
        row += 1;
        write_count_row(ws, row, "Cantidad de cambios entre cajas", tr.swaps_count, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Volumen de cambios entre cajas (Equiv. USD)", tr.swaps_volume_usd_equiv, false, &styles)?;
        row += 2;

        // 5. Ganancias Admin. de negocio
        ws.write_string_with_format(row, 0, "Ganancias Admin. de negocio", &styles.section)
            .map_err(xlsx_err)?;
        ws.write_string_with_format(row, 1, "Equiv. USD", &styles.section)
            .map_err(xlsx_err)?;
        row += 1;

        let pe = &summary.partner_earnings;
        write_metric_row(ws, row, "Pago % Admin. de negocio — Bitride (Equiv. USD)", pe.bitride_commission_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Mensajería — Forte Envíos (Equiv. USD)", pe.forte_delivery_fees_usd_equiv, false, &styles)?;
        row += 1;
        write_metric_row(ws, row, "Total Ganado Admin. de negocio (Equiv. USD)", pe.total_usd_equiv, true, &styles)?;
    }

    workbook.save_to_buffer().map_err(xlsx_err)
}

struct PdfCursor {
    doc: PdfDocumentReference,
    layer: PdfLayerReference,
    font_regular: IndirectFontRef,
    font_bold: IndirectFontRef,
    y_mm: f32,
    page_num: usize,
}

impl PdfCursor {
    fn new(title: &str) -> Result<Self, AppError> {
        let (doc, page1, layer1) =
            PdfDocument::new(sanitize_winansi(title), Mm(210.0), Mm(297.0), "Capa 1");
        let font_regular = doc
            .add_builtin_font(BuiltinFont::Helvetica)
            .map_err(|e| AppError::Internal(format!("Error cargando fuente PDF: {e}")))?;
        let font_bold = doc
            .add_builtin_font(BuiltinFont::HelveticaBold)
            .map_err(|e| AppError::Internal(format!("Error cargando fuente negrita PDF: {e}")))?;
        let layer = doc.get_page(page1).get_layer(layer1);

        Ok(Self {
            doc,
            layer,
            font_regular,
            font_bold,
            y_mm: 282.0,
            page_num: 1,
        })
    }

    fn set_color(&self, r: f32, g: f32, b: f32) {
        self.layer
            .set_fill_color(PdfColor::Rgb(Rgb::new(r, g, b, None)));
    }

    fn draw_text(&self, text: &str, size_pt: f32, x_mm: f32, y_mm: f32, bold: bool) {
        let font = if bold {
            &self.font_bold
        } else {
            &self.font_regular
        };
        self.layer.use_text(
            sanitize_winansi(text),
            size_pt,
            Mm(x_mm),
            Mm(y_mm),
            font,
        );
    }

    fn draw_rule(&self, y_mm: f32) {
        self.set_color(0.72, 0.76, 0.82);
        self.draw_text(
            "____________________________________________________________________________________________________",
            7.5,
            12.0,
            y_mm,
            false,
        );
        self.set_color(0.08, 0.11, 0.16);
    }

    fn new_page(&mut self, continuation_title: &str) {
        let (page_idx, layer_idx) = self.doc.add_page(Mm(210.0), Mm(297.0), "Capa 1");
        self.layer = self.doc.get_page(page_idx).get_layer(layer_idx);
        self.page_num += 1;
        self.y_mm = 282.0;

        self.set_color(0.35, 0.40, 0.48);
        self.draw_text(
            &format!("{continuation_title} · Página {}", self.page_num),
            8.5,
            12.0,
            self.y_mm,
            true,
        );
        self.y_mm -= 3.0;
        self.draw_rule(self.y_mm);
        self.y_mm -= 6.0;
        self.set_color(0.08, 0.11, 0.16);
    }

    fn ensure_space(&mut self, needed_mm: f32, continuation_title: &str) -> bool {
        if self.y_mm - needed_mm < 15.0 {
            self.new_page(continuation_title);
            true
        } else {
            false
        }
    }
}

fn draw_passbook_table_header(pdf: &mut PdfCursor) {
    pdf.set_color(0.10, 0.15, 0.24);
    pdf.draw_text("Fecha", 8.0, 12.0, pdf.y_mm, true);
    pdf.draw_text("Ref", 8.0, 39.0, pdf.y_mm, true);
    pdf.draw_text("Concepto", 8.0, 56.0, pdf.y_mm, true);
    pdf.draw_text("Entrada", 8.0, 122.0, pdf.y_mm, true);
    pdf.draw_text("Salida", 8.0, 148.0, pdf.y_mm, true);
    pdf.draw_text("Saldo", 8.0, 174.0, pdf.y_mm, true);
    pdf.y_mm -= 2.0;
    pdf.draw_rule(pdf.y_mm);
    pdf.y_mm -= 4.5;
}

fn draw_passbook_continuation_header(pdf: &mut PdfCursor, passbook: &AccountPassbook) {
    pdf.set_color(0.06, 0.10, 0.18);
    pdf.draw_text(
        &format!(
            "Libreta: {} ({}) (cont.)",
            passbook.account_name,
            currency_es(passbook.currency)
        ),
        9.5,
        12.0,
        pdf.y_mm,
        true,
    );
    pdf.y_mm -= 4.5;
    draw_passbook_table_header(pdf);
}

fn build_pdf_bytes(
    balances: &AccountsBalancesResponse,
    summary: &StatsSummaryResponse,
    passbooks: &[AccountPassbook],
) -> Result<Vec<u8>, AppError> {
    let title = "Estado de Cuenta — Cuadre";
    let mut pdf = PdfCursor::new(title)?;

    // Encabezado principal
    pdf.set_color(0.06, 0.10, 0.18);
    pdf.draw_text(title, 15.0, 12.0, pdf.y_mm, true);
    pdf.y_mm -= 5.5;

    pdf.set_color(0.30, 0.35, 0.42);
    pdf.draw_text(
        &format!(
            "Período: {} al {} (UTC)   |   Emitido: {} UTC",
            summary.from.format("%Y-%m-%d"),
            summary.to.format("%Y-%m-%d"),
            Utc::now().format("%Y-%m-%d %H:%M")
        ),
        8.5,
        12.0,
        pdf.y_mm,
        false,
    );
    pdf.y_mm -= 4.2;
    pdf.draw_text(
        &format!(
            "Tasa de referencia Yadio: 1 USD = {} CUP{}",
            round_2dp(balances.fx_rate.cup_per_usd),
            if balances.fx_rate.stale {
                " (respaldo histórico)"
            } else {
                ""
            }
        ),
        8.5,
        12.0,
        pdf.y_mm,
        false,
    );
    pdf.y_mm -= 2.5;
    pdf.draw_rule(pdf.y_mm);
    pdf.y_mm -= 6.5;

    // Sección 1: Saldos Actuales por Caja
    pdf.set_color(0.06, 0.10, 0.18);
    pdf.draw_text("Saldos Actuales por Caja", 11.0, 12.0, pdf.y_mm, true);
    pdf.y_mm -= 5.0;

    pdf.draw_text("Caja", 8.0, 12.0, pdf.y_mm, true);
    pdf.draw_text("Mon.", 8.0, 56.0, pdf.y_mm, true);
    pdf.draw_text("Físico", 8.0, 70.0, pdf.y_mm, true);
    pdf.draw_text("Retenido", 8.0, 94.0, pdf.y_mm, true);
    pdf.draw_text("Por recibir", 8.0, 118.0, pdf.y_mm, true);
    pdf.draw_text("Por entregar", 8.0, 142.0, pdf.y_mm, true);
    pdf.draw_text("Disponible", 8.0, 168.0, pdf.y_mm, true);
    pdf.y_mm -= 2.0;
    pdf.draw_rule(pdf.y_mm);
    pdf.y_mm -= 4.5;

    for acc in &balances.accounts {
        pdf.draw_text(&truncate_chars(&acc.name, 22), 8.0, 12.0, pdf.y_mm, false);
        pdf.draw_text(currency_es(acc.currency), 8.0, 56.0, pdf.y_mm, false);
        pdf.draw_text(
            &round_2dp(acc.physical_balance).to_string(),
            8.0,
            70.0,
            pdf.y_mm,
            false,
        );
        pdf.draw_text(
            &round_2dp(acc.held_balance).to_string(),
            8.0,
            94.0,
            pdf.y_mm,
            false,
        );
        pdf.draw_text(
            &round_2dp(acc.floating_in).to_string(),
            8.0,
            118.0,
            pdf.y_mm,
            false,
        );
        pdf.draw_text(
            &round_2dp(acc.floating_out).to_string(),
            8.0,
            142.0,
            pdf.y_mm,
            false,
        );
        if acc.has_deficit {
            pdf.set_color(0.80, 0.15, 0.15);
        }
        pdf.draw_text(
            &round_2dp(acc.available_balance).to_string(),
            8.0,
            168.0,
            pdf.y_mm,
            acc.has_deficit,
        );
        pdf.set_color(0.08, 0.11, 0.16);
        pdf.y_mm -= 4.5;
    }

    pdf.set_color(0.15, 0.22, 0.35);
    pdf.draw_text(
        &format!(
            "Totales Equiv. USD — Físico: ${}  |  Retenido: ${}  |  Disponible: ${}  |  Proyectado: ${}",
            balances.totals_usd_equiv.physical_usd,
            balances.totals_usd_equiv.held_usd,
            balances.totals_usd_equiv.available_usd,
            balances.totals_usd_equiv.projected_usd
        ),
        8.2,
        12.0,
        pdf.y_mm,
        true,
    );
    pdf.y_mm -= 2.5;
    pdf.draw_rule(pdf.y_mm);
    pdf.y_mm -= 6.5;

    // Sección 2: Resumen Financiero del Período
    pdf.set_color(0.06, 0.10, 0.18);
    pdf.draw_text("Resumen Financiero del Período", 11.0, 12.0, pdf.y_mm, true);
    pdf.y_mm -= 5.0;

    let bo = &summary.bitride_operating;
    let bc = &summary.bitride_capital;
    let fe = &summary.forte_envios;
    let tr = &summary.treasury;
    let pe = &summary.partner_earnings;

    let summary_lines: Vec<(&str, String)> = vec![
        (
            "Bitride — Operación Diaria",
            format!(
                "Rentas MN: {} CUP (${} USD) | Extranj.: ${} | Daños: ${} | % Admin. de negocio: ${} | Mant.: ${} | Neto Op.: ${} USD",
                bo.rentals_mn_cup,
                bo.rentals_mn_usd_equiv,
                bo.rentals_foreign_usd,
                bo.damage_charges_usd,
                bo.partner_commission_usd_equiv,
                bo.maintenance_usd_equiv,
                bo.net_operating_usd
            ),
        ),
        (
            "Bitride — Capital y Flota",
            format!(
                "Compras moto: ${} | Ventas moto: ${} | Inversiones: ${} | Flujo Neto Capital: ${} USD",
                bc.moto_purchases_usd_equiv,
                bc.moto_sales_usd_equiv,
                bc.investments_usd_equiv,
                bc.net_capital_usd
            ),
        ),
        (
            "Forte Envíos",
            format!(
                "Remesas: {} (sin foto: {}) | Entregado: ${} USD + {} CUP (Total: ${} USD) | Mensajería: ${} | Com. ext.: ${}",
                fe.remittances_count,
                fe.missing_proof_count,
                fe.delivered_usd,
                fe.delivered_cup,
                fe.delivered_total_usd_equiv,
                fe.delivery_fees_usd_equiv,
                fe.external_commission_usd
            ),
        ),
        (
            "Fondeos y Cambios",
            format!(
                "Fondeos recibidos: ${} USD | Cambios: {} (Volumen: ${} USD)",
                tr.funding_usd_equiv, tr.swaps_count, tr.swaps_volume_usd_equiv
            ),
        ),
        (
            "Ganancias Admin. de negocio",
            format!(
                "Comisión Bitride: ${} USD | Mensajería Forte Envíos: ${} USD | Total Admin. de negocio: ${} USD",
                pe.bitride_commission_usd_equiv,
                pe.forte_delivery_fees_usd_equiv,
                pe.total_usd_equiv
            ),
        ),
    ];

    for (heading, detail) in summary_lines {
        let detail_lines = wrap_pdf_lines(&detail, 110, 2);
        let needed = if detail_lines.len() > 1 { 14.5 } else { 11.0 };
        pdf.ensure_space(needed, title);
        pdf.set_color(0.10, 0.15, 0.24);
        pdf.draw_text(heading, 8.5, 12.0, pdf.y_mm, true);
        pdf.y_mm -= 4.0;
        pdf.set_color(0.20, 0.24, 0.30);
        for (idx, line) in detail_lines.iter().enumerate() {
            if idx > 0 {
                pdf.y_mm -= 3.5;
            }
            pdf.draw_text(line, 7.8, 14.0, pdf.y_mm, false);
        }
        pdf.y_mm -= 5.0;
    }

    pdf.draw_rule(pdf.y_mm + 1.5);
    pdf.y_mm -= 5.5;

    // Sección 3+: Libretas por Caja (solo cajas con movimientos en el período o saldo distinto de 0)
    let active_passbooks: Vec<&AccountPassbook> = passbooks
        .iter()
        .filter(|pb| {
            !pb.entries.is_empty()
                || pb.opening_balance != Decimal::ZERO
                || pb.closing_balance != Decimal::ZERO
        })
        .collect();

    if active_passbooks.is_empty() {
        pdf.ensure_space(12.0, title);
        pdf.set_color(0.40, 0.45, 0.52);
        pdf.draw_text(
            "No hubo movimientos ni saldos registrados en las cajas durante el período.",
            8.5,
            12.0,
            pdf.y_mm,
            false,
        );
    } else {
        for pb in active_passbooks {
            // Espacio mínimo para título de caja + encabezado de tabla + fila Saldo anterior
            pdf.ensure_space(22.0, title);

            pdf.set_color(0.06, 0.10, 0.18);
            pdf.draw_text(
                &format!("Libreta — {} ({})", pb.account_name, currency_es(pb.currency)),
                10.5,
                12.0,
                pdf.y_mm,
                true,
            );
            pdf.y_mm -= 4.8;
            draw_passbook_table_header(&mut pdf);

            // Fila Saldo anterior
            pdf.set_color(0.15, 0.22, 0.35);
            pdf.draw_text(
                &summary.from.format("%Y-%m-%d").to_string(),
                7.6,
                12.0,
                pdf.y_mm,
                true,
            );
            pdf.draw_text("-", 7.6, 39.0, pdf.y_mm, true);
            pdf.draw_text("Saldo anterior", 7.6, 56.0, pdf.y_mm, true);
            pdf.draw_text(
                &round_2dp(pb.opening_balance).to_string(),
                7.6,
                174.0,
                pdf.y_mm,
                true,
            );
            pdf.y_mm -= 4.4;

            // Movimientos en orden cronológico ascendente
            for entry in &pb.entries {
                let concept_lines = wrap_pdf_lines(&entry.concept, 38, 2);
                let needed_mm = if concept_lines.len() > 1 { 10.0 } else { 6.5 };
                if pdf.ensure_space(needed_mm, title) {
                    draw_passbook_continuation_header(&mut pdf, pb);
                }

                let row_y = pdf.y_mm;
                pdf.set_color(0.08, 0.11, 0.16);
                pdf.draw_text(
                    &entry.effective_at.format("%Y-%m-%d %H:%M").to_string(),
                    7.4,
                    12.0,
                    row_y,
                    false,
                );
                pdf.draw_text(&truncate_chars(&entry.ref_label, 12), 7.4, 39.0, row_y, false);
                for (idx, line) in concept_lines.iter().enumerate() {
                    pdf.draw_text(line, 7.4, 56.0, row_y - (idx as f32 * 3.3), false);
                }

                if let Some(in_amt) = entry.entrada {
                    pdf.set_color(0.08, 0.45, 0.22);
                    pdf.draw_text(&round_2dp(in_amt).to_string(), 7.4, 122.0, row_y, false);
                }
                if let Some(out_amt) = entry.salida {
                    pdf.set_color(0.72, 0.15, 0.15);
                    pdf.draw_text(&round_2dp(out_amt).to_string(), 7.4, 148.0, row_y, false);
                }
                pdf.set_color(0.08, 0.11, 0.16);
                pdf.draw_text(
                    &round_2dp(entry.running_balance).to_string(),
                    7.4,
                    174.0,
                    row_y,
                    false,
                );
                pdf.y_mm = row_y - if concept_lines.len() > 1 { 7.6 } else { 4.3 };
            }

            // Fila Saldo final
            if pdf.ensure_space(8.5, title) {
                draw_passbook_continuation_header(&mut pdf, pb);
            }
            pdf.draw_rule(pdf.y_mm + 2.2);
            pdf.y_mm -= 1.8;

            pdf.set_color(0.06, 0.10, 0.18);
            pdf.draw_text(
                &summary.to.format("%Y-%m-%d").to_string(),
                7.6,
                12.0,
                pdf.y_mm,
                true,
            );
            pdf.draw_text("-", 7.6, 39.0, pdf.y_mm, true);
            pdf.draw_text("Saldo final", 7.6, 56.0, pdf.y_mm, true);
            pdf.draw_text(
                &round_2dp(pb.total_in).to_string(),
                7.6,
                122.0,
                pdf.y_mm,
                true,
            );
            pdf.draw_text(
                &round_2dp(pb.total_out).to_string(),
                7.6,
                148.0,
                pdf.y_mm,
                true,
            );
            pdf.draw_text(
                &round_2dp(pb.closing_balance).to_string(),
                7.6,
                174.0,
                pdf.y_mm,
                true,
            );
            pdf.y_mm -= 7.5;
        }
    }

    pdf.doc
        .save_to_bytes()
        .map_err(|e| AppError::Internal(format!("Error generando archivo PDF: {e}")))
}

fn attachment_response(
    bytes: Vec<u8>,
    content_type: &'static str,
    filename: String,
) -> Result<Response, AppError> {
    let disposition = format!("attachment; filename=\"{filename}\"");
    let disp_val = HeaderValue::from_str(&disposition)
        .map_err(|e| AppError::Internal(format!("Header Content-Disposition inválido: {e}")))?;
    let ct_val = HeaderValue::from_static(content_type);

    let mut resp = (StatusCode::OK, bytes).into_response();
    resp.headers_mut().insert(header::CONTENT_TYPE, ct_val);
    resp.headers_mut()
        .insert(header::CONTENT_DISPOSITION, disp_val);
    Ok(resp)
}

async fn load_export_context(
    state: &AppState,
    user: &AuthUser,
    query: &ListOperationsQuery,
) -> Result<(AccountsBalancesResponse, StatsSummaryResponse, Vec<AccountPassbook>), AppError> {
    let (from, to) = resolve_date_range(query.from, query.to)?;
    let Json(balances) = crate::accounts::get_balances(State(state.clone()), user.clone()).await?;
    let summary = compute_summary(state, from, to).await?;
    let passbooks = fetch_account_passbooks(state, &balances, from, to).await?;
    Ok((balances, summary, passbooks))
}

/// `GET /api/exports/excel?from=ISO&to=ISO&...`
pub async fn export_excel(
    State(state): State<AppState>,
    user: AuthUser,
    Query(query): Query<ListOperationsQuery>,
) -> Result<Response, AppError> {
    let (balances, summary, passbooks) = load_export_context(&state, &user, &query).await?;
    let bytes = build_excel_bytes(&balances, &summary, &passbooks)?;
    let filename = format!("estado-cuenta-{}.xlsx", Utc::now().format("%Y%m%d"));

    attachment_response(
        bytes,
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        filename,
    )
}

/// `GET /api/exports/pdf?from=ISO&to=ISO&...`
pub async fn export_pdf(
    State(state): State<AppState>,
    user: AuthUser,
    Query(query): Query<ListOperationsQuery>,
) -> Result<Response, AppError> {
    let (balances, summary, passbooks) = load_export_context(&state, &user, &query).await?;
    let bytes = build_pdf_bytes(&balances, &summary, &passbooks)?;
    let filename = format!("estado-cuenta-{}.pdf", Utc::now().format("%Y%m%d"));

    attachment_response(bytes, "application/pdf", filename)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::AccountKind;
    use chrono::TimeZone;
    use serde_json::json;
    use std::str::FromStr;

    fn dec(s: &str) -> Decimal {
        Decimal::from_str(s).unwrap()
    }

    #[test]
    fn spanish_labels_have_no_english_terms() {
        assert_eq!(op_type_es(OpType::Swap), "Cambio entre cajas");
        assert_eq!(op_type_es(OpType::PartnerDeliveryFee), "Mensajería");
        assert_eq!(
            op_type_es(OpType::PartnerCommission),
            "Pago % Admin. de negocio"
        );
        assert_eq!(op_type_es(OpType::DamageCharge), "Cobro de seguro / daños");
    }

    #[test]
    fn sanitize_winansi_preserves_spanish_and_replaces_unsupported_chars() {
        let input = "Remesa · María José — 100 € → La Habana 🎉";
        let out = sanitize_winansi(input);
        assert_eq!(out, "Remesa · María José — 100 € -> La Habana ");
    }

    #[test]
    fn sanitize_spanish_text_translates_legacy_descriptions() {
        assert_eq!(
            sanitize_spanish_text("Swap USD Efectivo → CUP Efectivo"),
            "Cambio USD Efectivo → CUP Efectivo"
        );
        assert_eq!(
            sanitize_spanish_text("Mensajería Partner · Playa"),
            "Mensajería · Playa"
        );
        assert_eq!(
            sanitize_spanish_text("Mensajería Socio · Playa"),
            "Mensajería · Playa"
        );
        assert_eq!(
            sanitize_spanish_text("Pago % Partner · CUP Efectivo"),
            "Pago % Admin. de negocio · CUP Efectivo"
        );
        assert_eq!(
            sanitize_spanish_text("Pago % Socio · CUP Efectivo"),
            "Pago % Admin. de negocio · CUP Efectivo"
        );
    }

    #[test]
    fn wrap_pdf_lines_wraps_words_into_two_lines_without_truncating_names() {
        assert_eq!(wrap_pdf_lines("Fondeo USD Efectivo", 38, 2), vec!["Fondeo USD Efectivo"]);

        let long_concept = "Remesa — Remesa USD Efectivo · María Pérez (Portón azul)";
        let wrapped = wrap_pdf_lines(long_concept, 38, 2);
        assert_eq!(
            wrapped,
            vec![
                "Remesa — Remesa USD Efectivo · María",
                "Pérez (Portón azul)"
            ]
        );

        let very_long = "Remesa — Entrega especial · Alejandro Fernández Gutiérrez de la Torre y Mendoza";
        let capped = wrap_pdf_lines(very_long, 38, 2);
        assert_eq!(capped.len(), 2);
        assert!(capped[0].chars().count() <= 38);
        assert!(capped[1].chars().count() <= 38);
        assert!(capped[1].ends_with("..."));
    }

    #[test]
    fn format_ref_label_uses_rem_prefix_when_present() {
        assert_eq!(format_ref_label(12, Some(1)), "REM-0001");
        assert_eq!(format_ref_label(45, Some(42)), "REM-0042");
        assert_eq!(format_ref_label(99, None), "#99");
    }

    #[test]
    fn passbook_running_balance_computes_opening_in_out_and_closing() {
        let usd_id = Uuid::new_v4();
        let accounts = vec![AccountBalanceDto {
            id: usd_id,
            code: "usd_cash".into(),
            name: "USD Efectivo".into(),
            currency: CurrencyCode::Usd,
            kind: AccountKind::Cash,
            completed_balance: dec("450.00"),
            held_balance: dec("0.00"),
            physical_balance: dec("450.00"),
            floating_in: dec("0.00"),
            floating_out: dec("0.00"),
            available_balance: dec("450.00"),
            projected_balance: dec("450.00"),
            has_deficit: false,
        }];
        let mut opening_map = HashMap::new();
        opening_map.insert(usd_id, dec("500.00"));

        let t1 = Utc.with_ymd_and_hms(2026, 12, 10, 10, 0, 0).unwrap();
        let t2 = Utc.with_ymd_and_hms(2026, 12, 11, 12, 0, 0).unwrap();
        let rows = vec![
            PassbookLegRow {
                account_id: usd_id,
                folio: 10,
                remittance_number: Some(1),
                op_type: OpType::Remittance,
                effective_at: t1,
                description: "Remesa USD Efectivo · Playa".into(),
                comment: None,
                metadata: json!({ "recipient": "María" }),
                amount: dec("-100.00"),
            },
            PassbookLegRow {
                account_id: usd_id,
                folio: 11,
                remittance_number: None,
                op_type: OpType::Funding,
                effective_at: t2,
                description: "Fondeo USD Efectivo".into(),
                comment: Some("Recarga".into()),
                metadata: json!({}),
                amount: dec("50.00"),
            },
        ];

        let passbooks = build_account_passbooks(&accounts, &opening_map, rows);
        assert_eq!(passbooks.len(), 1);
        let pb = &passbooks[0];
        assert_eq!(pb.opening_balance, dec("500.00"));
        assert_eq!(pb.total_in, dec("50.00"));
        assert_eq!(pb.total_out, dec("100.00"));
        assert_eq!(pb.closing_balance, dec("450.00"));
        assert_eq!(pb.entries.len(), 2);

        assert_eq!(pb.entries[0].ref_label, "REM-0001");
        assert_eq!(pb.entries[0].entrada, None);
        assert_eq!(pb.entries[0].salida, Some(dec("100.00")));
        assert_eq!(pb.entries[0].running_balance, dec("400.00"));

        assert_eq!(pb.entries[1].ref_label, "#11");
        assert_eq!(pb.entries[1].entrada, Some(dec("50.00")));
        assert_eq!(pb.entries[1].salida, None);
        assert_eq!(pb.entries[1].running_balance, dec("450.00"));
    }
}
