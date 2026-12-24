set -euo pipefail

root=$PWD/remote
export RCLONE_CONFIG_B2_TYPE=alias RCLONE_CONFIG_B2_REMOTE=$root
echo id >key_id
echo key >app_key
export B2_METRICS_KEY_ID_FILE=key_id B2_METRICS_APP_KEY_FILE=app_key
export B2_METRICS_LOG_BUCKET=logs B2_METRICS_BUCKETS=data
export B2_METRICS_STATE_FILE=state.json B2_METRICS_IMPORT_URL=unused

day() { echo "$root/logs/data/acct/region/data/$(date -u -d "$1" +%Y/%m/%d)"; }
line() { echo "owner data [24/Dec/2026:00:00:00 +0000] 192.0.2.1 identity:account:x REQ $1 some/key \"GET /data/some/key HTTP/1.1\" $2 - $3 100 5 4 \"-\" \"agent with spaces\" -"; }
expect() { grep -qxF "$1" pushed || { echo "missing: $1"; cat pushed; exit 1; }; }

mkdir -p "$root/data" "$(day today)" "$(day '3 days ago')" "$(day '30 days ago')"
printf 12345 >"$root/data/object"
{ line REST.GET.OBJECT 200 10; line REST.GET.OBJECT 200 32; line REST.GET.OBJECT 404 -; } >"$(day today)/a"
line REST.GET.OBJECT 200 1000 >"$(day '30 days ago')/old"

b2-metrics
expect 'b2_bucket_bytes{bucket="data"} 5'
expect 'b2_bucket_objects{bucket="data"} 1'
expect 'b2_requests_total{bucket="data",operation="REST.GET.OBJECT",status="200"} 2'
expect 'b2_sent_bytes_total{bucket="data",operation="REST.GET.OBJECT",status="200"} 42'
expect 'b2_requests_total{bucket="data",operation="REST.GET.OBJECT",status="404"} 1'

# a late file adds to the totals; counted files are not counted again
line REST.GET.OBJECT 200 8 >"$(day '3 days ago')/late"
b2-metrics
expect 'b2_requests_total{bucket="data",operation="REST.GET.OBJECT",status="200"} 3'
expect 'b2_sent_bytes_total{bucket="data",operation="REST.GET.OBJECT",status="200"} 50'
