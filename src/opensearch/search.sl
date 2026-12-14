// Search and scroll APIs: search, search_with_scroll, scroll_next,
// clear_scroll, and search_raw.

import "json";

pub gc struct Hit[T] {
    index: str,
    id: str,
    score: opt[float],
    source: T,
}

pub gc struct SearchResponse[T] {
    took: int,
    timed_out: bool,
    total: int,
    total_relation: str,
    max_score: opt[float],
    hits: [Hit[T]],
    scroll_id: str,
    raw: str,
}

gc struct WireTotal {
    value: opt[int],
    relation: opt[str],
}

gc struct WireHit[T] {
    index: opt[str] `json:"_index"`,
    id: opt[str] `json:"_id"`,
    score: opt[float] `json:"_score"`,
    source: T `json:"_source"`,
}

gc struct WireHits[T] {
    total: opt[WireTotal],
    max_score: opt[float],
    hits: opt[[WireHit[T]]],
}

gc struct WireSearch[T] {
    took: opt[int],
    timed_out: opt[bool],
    scroll_id: opt[str] `json:"_scroll_id"`,
    hits: opt[WireHits[T]],
}

fn decode_search[T](body_str: str) -> result[SearchResponse[T], str] {
    let r: result[WireSearch[T], str] = json.decode(body_str);
    guard let w = r else |e| { return err("opensearch: decode search response: " + e); }
    let total = 0;
    let rel = "eq";
    let max_sc: opt[float] = none;
    let out_hits: [Hit[T]] = [];
    if let h = w.hits {
        max_sc = h.max_score;
        if let t = h.total {
            total = t.value ?? 0;
            rel = t.relation ?? "eq";
        }
        if let items = h.hits {
            for item in items {
                push(out_hits, Hit {
                    index: item.index ?? "",
                    id: item.id ?? "",
                    score: item.score,
                    source: item.source,
                });
            }
        }
    }
    return ok(SearchResponse {
        took: w.took ?? 0,
        timed_out: w.timed_out ?? false,
        total: total,
        total_relation: rel,
        max_score: max_sc,
        hits: out_hits,
        scroll_id: w.scroll_id ?? "",
        raw: body_str,
    });
}

// Run a search query and return the raw JSON string (useful for aggregations
// or custom projections). Pass `index == ""` to search across all indices.
pub fn search_raw(c: Client, index: str, query_json: str, deadline: until) -> result[str, str] {
    let path = "/_search";
    if len(index) > 0 {
        guard let _ok = check_index(index) else |e| { return err(e); }
        path = "/" + encode_segment(index) + "/_search";
    }
    let q: map[str]str = {};
    let body = b"{}";
    if len(query_json) > 0 {
        body = to_bytes(query_json);
    }
    guard let raw = do_raw(c, "POST", path, q, body, "application/json", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return ok(to_str(resp.body));
}

// Run a search query and decode each hit's `_source` into `T`.
pub fn search[T](c: Client, index: str, query_json: str, deadline: until) -> result[SearchResponse[T], str] {
    guard let body_str = search_raw(c, index, query_json, deadline) else |e| { return err(e); }
    return decode_search(body_str);
}

// Start a scrolled search (e.g. `scroll = "2m"`).
pub fn search_with_scroll[T](
    c: Client,
    index: str,
    query_json: str,
    scroll: str,
    deadline: until,
) -> result[SearchResponse[T], str] {
    let path = "/_search";
    if len(index) > 0 {
        guard let _ok = check_index(index) else |e| { return err(e); }
        path = "/" + encode_segment(index) + "/_search";
    }
    let q: map[str]str = {"scroll": scroll};
    let body = b"{}";
    if len(query_json) > 0 {
        body = to_bytes(query_json);
    }
    guard let raw = do_raw(c, "POST", path, q, body, "application/json", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_search(to_str(resp.body));
}

// Fetch the next page of a scroll cursor.
pub fn scroll_next[T](
    c: Client,
    scroll_id: str,
    scroll: str,
    deadline: until,
) -> result[SearchResponse[T], str] {
    let payload = "{\"scroll\":" + json.encode(scroll) + ",\"scroll_id\":" + json.encode(scroll_id) + "}";
    let q: map[str]str = {};
    guard let raw = do_raw(c, "POST", "/_search/scroll", q, to_bytes(payload), "application/json", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return decode_search(to_str(resp.body));
}

pub fn clear_scroll(c: Client, scroll_id: str, deadline: until) -> result[bool, str] {
    let payload = "{\"scroll_id\":" + json.encode(scroll_id) + "}";
    let q: map[str]str = {};
    guard let raw = do_raw(c, "DELETE", "/_search/scroll", q, to_bytes(payload), "application/json", false, deadline) else |e| { return err(e); }
    guard let _resp = check_ok(raw) else |e| { return err(e); }
    return ok(true);
}
