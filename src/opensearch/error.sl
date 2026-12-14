// OpenSearch / Elasticsearch error parsing.

import "json";
import "strings";

pub gc struct ServerError {
    status: int,
    error_type: str,
    reason: str,
}

gc struct WireErrorDetail {
    error_type: opt[str] `json:"type"`,
    reason: opt[str],
}

gc struct WireErrorEnvelope {
    error: opt[WireErrorDetail],
    status: opt[int],
}

gc struct WireStringError {
    error: opt[str],
    status: opt[int],
}

pub fn parse_error(status: int, body: str) -> ServerError {
    let trimmed = strings.trim(body);
    if len(trimmed) > 0 && strings.has_prefix(trimmed, "{") {
        let r: result[WireErrorEnvelope, str] = json.decode(trimmed);
        if let env = r {
            if let det = env.error {
                let et = det.error_type ?? "";
                let rs = det.reason ?? "";
                if len(et) > 0 || len(rs) > 0 {
                    return ServerError { status: status, error_type: et, reason: rs };
                }
            }
        }
        let r2: result[WireStringError, str] = json.decode(trimmed);
        if let env2 = r2 {
            if let s = env2.error {
                if len(s) > 0 {
                    return ServerError { status: status, error_type: "", reason: s };
                }
            }
        }
    }
    let msg = trimmed;
    if len(msg) > 512 {
        msg = strings.slice(msg, 0, 512) + "...";
    }
    return ServerError { status: status, error_type: "", reason: msg };
}

pub fn format_error(e: ServerError) -> str {
    let out = "opensearch: HTTP " + to_str(e.status);
    if len(e.error_type) > 0 {
        out = out + " (" + e.error_type + ")";
    }
    if len(e.reason) > 0 {
        out = out + ": " + e.reason;
    }
    return out;
}
