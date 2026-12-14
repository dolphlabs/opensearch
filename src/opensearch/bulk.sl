// Bulk NDJSON API (`POST /_bulk`): index, create, update, and delete
// operations with per-item error inspection.

import "builder";
import "json";

pub gc struct BulkBatch {
    count: int,
    buf: builder.Str,
}

pub gc struct BulkItemError {
    op: str,
    index: str,
    id: str,
    status: int,
    error_type: str,
    reason: str,
}

pub gc struct BulkResponse {
    took: int,
    errors: bool,
    count: int,
    failed: [BulkItemError],
}

gc struct WireBulkErr {
    error_type: opt[str] `json:"type"`,
    reason: opt[str],
}

gc struct WireBulkOp {
    index: opt[str] `json:"_index"`,
    id: opt[str] `json:"_id"`,
    status: opt[int],
    error: opt[WireBulkErr],
}

gc struct WireBulkItem {
    index: opt[WireBulkOp],
    create: opt[WireBulkOp],
    update: opt[WireBulkOp],
    delete_op: opt[WireBulkOp] `json:"delete"`,
}

gc struct WireBulkResp {
    took: opt[int],
    errors: opt[bool],
    items: opt[[WireBulkItem]],
}

pub fn new_bulk() -> BulkBatch {
    return BulkBatch {
        count: 0,
        buf: builder.new_str(),
    };
}

pub fn bulk_len(b: BulkBatch) -> int {
    return b.count;
}

pub fn bulk_reset(b: BulkBatch) {
    b.buf.reset();
    b.count = 0;
}

fn write_action(b: BulkBatch, op: str, index: str, id: str) {
    b.buf.write("{\"");
    b.buf.write(op);
    b.buf.write("\":{\"_index\":");
    b.buf.write(json.encode(index));
    if len(id) > 0 {
        b.buf.write(",\"_id\":");
        b.buf.write(json.encode(id));
    }
    b.buf.write_line("}}");
}

pub fn bulk_index[T](b: BulkBatch, index: str, id: str, doc: T) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    write_action(b, "index", index, id);
    b.buf.write_line(json.encode(doc));
    b.count += 1;
    return ok(true);
}

pub fn bulk_create[T](b: BulkBatch, index: str, id: str, doc: T) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: bulk_create requires a non-empty id");
    }
    write_action(b, "create", index, id);
    b.buf.write_line(json.encode(doc));
    b.count += 1;
    return ok(true);
}

pub fn bulk_update(b: BulkBatch, index: str, id: str, partial_doc_json: str) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: bulk_update requires a non-empty id");
    }
    write_action(b, "update", index, id);
    b.buf.write("{\"doc\":");
    b.buf.write(partial_doc_json);
    b.buf.write_line("}");
    b.count += 1;
    return ok(true);
}

pub fn bulk_delete(b: BulkBatch, index: str, id: str) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: bulk_delete requires a non-empty id");
    }
    write_action(b, "delete", index, id);
    b.count += 1;
    return ok(true);
}

fn collect_op_error(op_name: str, op: WireBulkOp, out: [BulkItemError]) {
    if let err_det = op.error {
        push(out, BulkItemError {
            op: op_name,
            index: op.index ?? "",
            id: op.id ?? "",
            status: op.status ?? 0,
            error_type: err_det.error_type ?? "",
            reason: err_det.reason ?? "",
        });
    }
}

pub fn bulk_exec(c: Client, b: BulkBatch, refresh_mode: str, deadline: until) -> result[BulkResponse, str] {
    if b.count == 0 {
        let empty: [BulkItemError] = [];
        return ok(BulkResponse { took: 0, errors: false, count: 0, failed: empty });
    }
    guard let q = refresh_query(refresh_mode) else |e| { return err(e); }
    let payload = to_bytes(b.buf.finish());
    guard let raw = do_raw(c, "POST", "/_bulk", q, payload, "application/x-ndjson", false, deadline) else |e| {
        return err(e);
    }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    let r: result[WireBulkResp, str] = json.decode(to_str(resp.body));
    guard let w = r else |e| { return err("opensearch: decode bulk response: " + e); }

    let failed: [BulkItemError] = [];
    let item_count = 0;
    if let items = w.items {
        item_count = len(items);
        for item in items {
            if let op = item.index { collect_op_error("index", op, failed); }
            if let op = item.create { collect_op_error("create", op, failed); }
            if let op = item.update { collect_op_error("update", op, failed); }
            if let op = item.delete_op { collect_op_error("delete", op, failed); }
        }
    }
    bulk_reset(b);
    return ok(BulkResponse {
        took: w.took ?? 0,
        errors: w.errors ?? (len(failed) > 0),
        count: item_count,
        failed: failed,
    });
}
