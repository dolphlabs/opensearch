# opensearch

An OpenSearch and Elasticsearch REST client for slang. It manages indices and
mappings, performs typed document CRUD, runs full-text/DSL and scrolled
searches, executes NDJSON `_bulk` batches with per-item error inspection,
supports Basic, API Key, Bearer, and AWS SigV4 (`es` / `aoss`) authentication,
gzip compression, and multi-node round-robin failover.

Needs slang 0.3.0 or later.

```
pkg opensearch git https://github.com/dolphlabs/opensearch.git tag v0.1.0 dir src/opensearch
```

```slang
import "opensearch";
import "proc";
import "time";

gc struct Article {
    title: str,
    views: int,
}

let r = opensearch.from_env(proc.getenv);
guard let c = r else |e| { panic(e); }

let dl = until_of(time.mono() + 5_000_000_000);
let _ = opensearch.create_index(c, "articles", "", dl);
let _ = opensearch.index_doc(c, "articles", "1", Article { title: "Hello Slang", views: 42 }, "true", dl);

let sr: result[opensearch.SearchResponse[Article], str] = opensearch.search(
    c,
    "articles",
    "{\"query\":{\"match\":{\"title\":\"slang\"}}}",
    dl,
);
```

## Configuration

- `opensearch.connect(url)` parses one or more comma-separated `http(s)://[user[:pass]@]host[:port]` URLs.
- `opensearch.from_env(proc.getenv)` reads `OPENSEARCH_URL` (or `ELASTICSEARCH_URL`, default `http://localhost:9200`), plus optional `OPENSEARCH_API_KEY`, `OPENSEARCH_BEARER_TOKEN`, `OPENSEARCH_USER` / `OPENSEARCH_PASSWORD`, `OPENSEARCH_CA_PATH`, and `OPENSEARCH_COMPRESS`.
- `opensearch.new_client(cfg)` supports `AuthKind.None`, `AuthKind.Basic`, `AuthKind.ApiKey`, `AuthKind.Bearer`, and `AuthKind.SigV4` (for Amazon OpenSearch Service `es` and OpenSearch Serverless `aoss`).

`make test` runs unit and in-process mock-server tests. `make live` runs the
client against `opensearchproject/opensearch` in Docker. MIT licence.
