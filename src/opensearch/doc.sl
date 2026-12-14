// Document CRUD: index_doc, create_doc, get_doc, exists_doc, update_doc,
// delete_doc, and count.

import "json";

pub gc struct WriteResult {
    index: str,
    id: str,
    version: int,
    outcome: str,
    seq_no: int,
    primary_term: int,
}

pub gc struct GetResult[T] {
    index: str,
    id: str,
    version: int,
    found: bool,
    seq_no: int,
    primary_term: int,
    source: opt[T],
}

gc struct WireWrite {
    index: opt[str] `json:"_index"`,
    id: opt[str] `json:"_id"`,
    version: opt[int] `json:"_version"`,
    outcome: opt[str] `json:"result"`,
    seq_no: opt[int] `json:"_seq_no"`,
    primary_term: opt[int] `json:"_primary_term"`,
}

gc struct WireGet[T] {
    index: opt[str] `json:"_index"`,
    id: opt[str] `json:"_id"`,
    version: opt[int] `json:"_version"`,
    found: opt[bool],
    seq_no: opt[int] `json:"_seq_no"`,
    primary_term: opt[int] `json:"_primary_term"`,
    source: opt[T] `json:"_source"`,
}

gc struct WireCount {
    count: opt[int],
}

fn decode_write(body: bytes) -> result[WriteResult, str] {
    let r: result[WireWrite, str] = json.decode(to_str(body));
    guard let w = r else |e| { return err("opensearch: decode write response: " + e); }
    return ok(WriteResult {
        index: w.index ?? "",
        id: w.id ?? "",
        version: w.version ?? 0,
        outcome: w.outcome ?? "",
        seq_no: w.seq_no ?? 0,
        primary_term: w.primary_term ?? 0,
    });
}

// Index (upsert) a document. Pass `id == ""` to let the server generate an ID.
pub fn index_doc[T](
    c: Client,
    index: str,
    id: str,
    doc: T,
    refresh_mode: str,
    deadline: until,
) -> result[WriteResult, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    guard let q = refresh_query(refresh_mode) else |e| { return err(e); }
    let payload = to_bytes(json.encode(doc));
    let method = "POST";
    let path = "/" + encode_segment(index) + "/_doc";
    if len(id) > 0 {
        method = "PUT";
        path = path + "/" + encode_segment(id);
    }
    guard let raw = do_raw(c, method, path, q, payload, "application/json", false, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_write(resp.body);
}

// Create a document only if it does not already exist (fails with HTTP 409 otherwise).
pub fn create_doc[T](
    c: Client,
    index: str,
    id: str,
    doc: T,
    refresh_mode: str,
    deadline: until,
) -> result[WriteResult, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: create_doc requires a non-empty id");
    }
    guard let q = refresh_query(refresh_mode) else |e| { return err(e); }
    let payload = to_bytes(json.encode(doc));
    let path = "/" + encode_segment(index) + "/_create/" + encode_segment(id);
    guard let raw = do_raw(c, "PUT", path, q, payload, "application/json", false, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_write(resp.body);
}

// Fetch a document by ID. Returns `found: false, source: none` when 404.
pub fn get_doc[T](c: Client, index: str, id: str, deadline: until) -> result[GetResult[T], str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: get_doc requires a non-empty id");
    }
    let q: map[str]str = {};
    let path = "/" + encode_segment(index) + "/_doc/" + encode_segment(id);
    guard let raw = do_raw(c, "GET", path, q, b"", "", true, deadline) else |e| { return err(e); }
    if raw.status == 404 {
        let no_src: opt[T] = none;
        return ok(GetResult {
            index: index,
            id: id,
            version: 0,
            found: false,
            seq_no: 0,
            primary_term: 0,
            source: no_src,
        });
    }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    let r: result[WireGet[T], str] = json.decode(to_str(resp.body));
    guard let w = r else |e| { return err("opensearch: decode get response: " + e); }
    return ok(GetResult {
        index: w.index ?? index,
        id: w.id ?? id,
        version: w.version ?? 0,
        found: w.found ?? false,
        seq_no: w.seq_no ?? 0,
        primary_term: w.primary_term ?? 0,
        source: w.source,
    });
}

pub fn exists_doc(c: Client, index: str, id: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: exists_doc requires a non-empty id");
    }
    let q: map[str]str = {};
    let path = "/" + encode_segment(index) + "/_doc/" + encode_segment(id);
    guard let raw = do_raw(c, "HEAD", path, q, b"", "", true, deadline) else |e| { return err(e); }
    if raw.status == 200 {
        return ok(true);
    }
    if raw.status == 404 {
        return ok(false);
    }
    return err(format_error(parse_error(raw.status, to_str(raw.body))));
}

// Partial document update (`{"doc": <partial_doc_json>}`).
pub fn update_doc(
    c: Client,
    index: str,
    id: str,
    partial_doc_json: str,
    refresh_mode: str,
    deadline: until,
) -> result[WriteResult, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: update_doc requires a non-empty id");
    }
    guard let q = refresh_query(refresh_mode) else |e| { return err(e); }
    let payload = to_bytes("{\"doc\":" + partial_doc_json + "}");
    let path = "/" + encode_segment(index) + "/_update/" + encode_segment(id);
    guard let raw = do_raw(c, "POST", path, q, payload, "application/json", false, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_write(resp.body);
}

pub fn delete_doc(
    c: Client,
    index: str,
    id: str,
    refresh_mode: str,
    deadline: until,
) -> result[WriteResult, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    if len(id) == 0 {
        return err("opensearch: delete_doc requires a non-empty id");
    }
    guard let q = refresh_query(refresh_mode) else |e| { return err(e); }
    let path = "/" + encode_segment(index) + "/_doc/" + encode_segment(id);
    guard let raw = do_raw(c, "DELETE", path, q, b"", "", false, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_write(resp.body);
}

pub fn count(c: Client, index: str, query_json: str, deadline: until) -> result[int, str] {
    let path = "/_count";
    if len(index) > 0 {
        guard let _ok = check_index(index) else |e| { return err(e); }
        path = "/" + encode_segment(index) + "/_count";
    }
    let q: map[str]str = {};
    let body = b"";
    let ctype = "";
    if len(query_json) > 0 {
        body = to_bytes(query_json);
        ctype = "application/json";
    }
    guard let raw = do_raw(c, "POST", path, q, body, ctype, true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    let r: result[WireCount, str] = json.decode(to_str(resp.body));
    guard let w = r else |e| { return err("opensearch: decode count response: " + e); }
    return ok(w.count ?? 0);
}
