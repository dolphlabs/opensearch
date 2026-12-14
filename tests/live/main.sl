import "opensearch";
import "proc";
import "time";

gc struct Article {
    title: str,
    views: int,
}

let url = proc.getenv("OPENSEARCH_URL") ?? "http://localhost:19200";
let r = opensearch.connect(url);
guard let c = r else |e| { panic(e); }

let dl = until_of(time.mono() + 10_000_000_000);

guard let ok_ping = opensearch.ping(c, dl) else |e| { panic(e); }
println("ping=" + to_str(ok_ping));

if opensearch.index_exists(c, "live_articles", dl) ?? false {
    let _del = opensearch.delete_index(c, "live_articles", dl);
}
guard let _ci = opensearch.create_index(c, "live_articles", "{\"settings\":{\"number_of_shards\":1,\"number_of_replicas\":0}}", dl) else |e| { panic(e); }

let b = opensearch.new_bulk();
let _b1 = opensearch.bulk_index(b, "live_articles", "1", Article { title: "Slang Guide", views: 10 });
let _b2 = opensearch.bulk_index(b, "live_articles", "2", Article { title: "Zokor Framework", views: 25 });
guard let bres = opensearch.bulk_exec(c, b, "true", dl) else |e| { panic(e); }
println("bulk_errors=" + to_str(bres.errors) + " count=" + to_str(bres.count));

let sr: result[opensearch.SearchResponse[Article], str] = opensearch.search(
    c,
    "live_articles",
    "{\"query\":{\"match\":{\"title\":\"slang\"}}}",
    dl,
);
guard let sres = sr else |e| { panic(e); }
println("hits=" + to_str(len(sres.hits)));
println("top=" + sres.hits[0].source.title);
opensearch.close(c);
