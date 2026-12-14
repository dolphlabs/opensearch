// Cluster and index management: ping, info, cluster_health,
// create_index, delete_index, index_exists, refresh, mappings.

import "json";

pub gc struct ClusterInfo {
    name: str,
    cluster_name: str,
    version: str,
    distribution: str,
}

pub gc struct ClusterHealth {
    cluster_name: str,
    status: str,
    timed_out: bool,
    number_of_nodes: int,
    active_primary_shards: int,
    active_shards: int,
    unassigned_shards: int,
}

gc struct WireVersion {
    number: opt[str],
    distribution: opt[str],
}

gc struct WireInfo {
    name: opt[str],
    cluster_name: opt[str],
    version: opt[WireVersion],
}

gc struct WireHealth {
    cluster_name: opt[str],
    status: opt[str],
    timed_out: opt[bool],
    number_of_nodes: opt[int],
    active_primary_shards: opt[int],
    active_shards: opt[int],
    unassigned_shards: opt[int],
}

pub fn ping(c: Client, deadline: until) -> result[bool, str] {
    let q: map[str]str = {};
    guard let resp = do_raw(c, "HEAD", "/", q, b"", "", true, deadline) else |e| { return err(e); }
    return ok(resp.status >= 200 && resp.status < 300);
}

pub fn info(c: Client, deadline: until) -> result[ClusterInfo, str] {
    let q: map[str]str = {};
    guard let raw = do_raw(c, "GET", "/", q, b"", "", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    let r: result[WireInfo, str] = json.decode(to_str(resp.body));
    guard let w = r else |e| { return err("opensearch: decode info: " + e); }
    let ver = "";
    let dist = "";
    if let v = w.version {
        ver = v.number ?? "";
        dist = v.distribution ?? "";
    }
    return ok(ClusterInfo {
        name: w.name ?? "",
        cluster_name: w.cluster_name ?? "",
        version: ver,
        distribution: dist,
    });
}

pub fn cluster_health(c: Client, deadline: until) -> result[ClusterHealth, str] {
    let q: map[str]str = {};
    guard let raw = do_raw(c, "GET", "/_cluster/health", q, b"", "", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    let r: result[WireHealth, str] = json.decode(to_str(resp.body));
    guard let w = r else |e| { return err("opensearch: decode cluster health: " + e); }
    return ok(ClusterHealth {
        cluster_name: w.cluster_name ?? "",
        status: w.status ?? "",
        timed_out: w.timed_out ?? false,
        number_of_nodes: w.number_of_nodes ?? 0,
        active_primary_shards: w.active_primary_shards ?? 0,
        active_shards: w.active_shards ?? 0,
        unassigned_shards: w.unassigned_shards ?? 0,
    });
}

pub fn create_index(c: Client, index: str, body_json: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    let body = b"";
    let ctype = "";
    if len(body_json) > 0 {
        body = to_bytes(body_json);
        ctype = "application/json";
    }
    guard let raw = do_raw(c, "PUT", "/" + encode_segment(index), q, body, ctype, false, deadline) else |e| { return err(e); }
    guard let _resp = check_ok(raw) else |e| { return err(e); }
    return ok(true);
}

pub fn delete_index(c: Client, index: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    guard let raw = do_raw(c, "DELETE", "/" + encode_segment(index), q, b"", "", false, deadline) else |e| { return err(e); }
    guard let _resp = check_ok(raw) else |e| { return err(e); }
    return ok(true);
}

pub fn index_exists(c: Client, index: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    guard let raw = do_raw(c, "HEAD", "/" + encode_segment(index), q, b"", "", true, deadline) else |e| { return err(e); }
    if raw.status == 200 {
        return ok(true);
    }
    if raw.status == 404 {
        return ok(false);
    }
    return err(format_error(parse_error(raw.status, to_str(raw.body))));
}

pub fn refresh(c: Client, index: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    guard let raw = do_raw(c, "POST", "/" + encode_segment(index) + "/_refresh", q, b"", "", false, deadline) else |e| { return err(e); }
    guard let _resp = check_ok(raw) else |e| { return err(e); }
    return ok(true);
}

pub fn get_mapping(c: Client, index: str, deadline: until) -> result[str, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    guard let raw = do_raw(c, "GET", "/" + encode_segment(index) + "/_mapping", q, b"", "", true, deadline) else |e| { return err(e); }
    guard let resp = check_ok(raw) else |e| { return err(e); }
    return ok(to_str(resp.body));
}

pub fn put_mapping(c: Client, index: str, mapping_json: str, deadline: until) -> result[bool, str] {
    guard let _ok = check_index(index) else |e| { return err(e); }
    let q: map[str]str = {};
    guard let raw = do_raw(c, "PUT", "/" + encode_segment(index) + "/_mapping", q, to_bytes(mapping_json), "application/json", false, deadline) else |e| { return err(e); }
    guard let _resp = check_ok(raw) else |e| { return err(e); }
    return ok(true);
}
