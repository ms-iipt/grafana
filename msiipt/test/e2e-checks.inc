# create_ds <json> -> prints uid
create_ds() { api -X POST "$BASE/api/datasources" -d "$1" | jq -r '.datasource.uid // empty' 2>/dev/null; }
# health_check <label> <uid> <want: ok|any>
health_check() {
  local h; h=$(api "$BASE/api/datasources/uid/$2/health")
  if [ "$3" = ok ]; then echo "$h" | jq -e '.status=="OK"' >/dev/null 2>&1
  else echo "$h" | jq -e 'has("status") and has("message")' >/dev/null 2>&1; fi
  check "$1 backend health ($3)" $? "$(echo "$h" | jq -c '{status,message}' 2>/dev/null | cut -c1-150)"
}

uid=$(create_ds '{"name":"e2e-prom","type":"prometheus","access":"proxy","url":"http://localhost:3000"}'); PROM=$uid
health_check prometheus "$uid" any
uid=$(create_ds '{"name":"e2e-pg","type":"grafana-postgresql-datasource","access":"proxy","url":"localhost:5432","user":"e2e","jsonData":{"database":"e2e","sslmode":"disable"},"secureJsonData":{"password":"e2e"}}')
health_check postgresql "$uid" any
uid=$(create_ds '{"name":"e2e-mysql","type":"mysql","access":"proxy","url":"localhost:3306","user":"e2e","jsonData":{"database":"e2e"},"secureJsonData":{"password":"e2e"}}')
health_check mysql "$uid" any
uid=$(create_ds '{"name":"e2e-influx","type":"influxdb","access":"proxy","url":"http://localhost:8086","jsonData":{"dbName":"e2e"}}')
health_check influxdb "$uid" any
uid=$(create_ds '{"name":"e2e-es","type":"elasticsearch","access":"proxy","url":"http://localhost:9200","jsonData":{"index":"e2e","timeField":"@timestamp"}}')
health_check elasticsearch "$uid" any
uid=$(create_ds '{"name":"e2e-csv","type":"marcusolsson-csv-datasource","access":"proxy","url":"http://localhost:3000/robots.txt","jsonData":{"storage":"http"}}')
health_check csv "$uid" any

# Live Redis: the redis container shares the pod network.
$P exec gf-e2e-redis redis-cli set e2e-key hello-from-redis >/dev/null 2>&1
uid=$(create_ds '{"name":"e2e-redis","type":"redis-datasource","access":"proxy","url":"redis://localhost:6379","jsonData":{"client":"standalone","poolSize":5,"timeout":10}}')
health_check redis "$uid" ok
q=$(api -X POST "$BASE/api/ds/query" -d "{\"from\":\"now-1h\",\"to\":\"now\",\"queries\":[{\"refId\":\"A\",\"datasource\":{\"uid\":\"$uid\"},\"type\":\"command\",\"command\":\"get\",\"keyName\":\"e2e-key\"}]}")
echo "$q" | jq -e '[.results.A.frames[]?.data.values[]?[]?] | index("hello-from-redis") != null' >/dev/null 2>&1
check "redis query GET e2e-key" $? "$(echo "$q" | jq -c '[.results.A.frames[]?.data.values]' 2>/dev/null | cut -c1-120)$(echo "$q" | jq -r '.results.A.error // empty' 2>/dev/null)"

# Redis through Sentinel: the plugin asks the sentinel for master "mymaster", then queries it.
sm=$($P exec gf-e2e-sentinel redis-cli -p 26379 sentinel get-master-addr-by-name mymaster 2>/dev/null | tr '\n' ':')
echo "INFO  sentinel reports master at ${sm%:}"
uid=$(create_ds '{"name":"e2e-redis-sentinel","type":"redis-datasource","access":"proxy","url":"localhost:26379","jsonData":{"client":"sentinel","sentinelName":"mymaster","poolSize":5,"timeout":10}}')
health_check redis-sentinel "$uid" ok
q=$(api -X POST "$BASE/api/ds/query" -d "{\"from\":\"now-1h\",\"to\":\"now\",\"queries\":[{\"refId\":\"A\",\"datasource\":{\"uid\":\"$uid\"},\"type\":\"command\",\"command\":\"get\",\"keyName\":\"e2e-key\"}]}")
echo "$q" | jq -e '[.results.A.frames[]?.data.values[]?[]?] | index("hello-from-redis") != null' >/dev/null 2>&1
check "redis-sentinel query GET e2e-key" $? "$(echo "$q" | jq -c '[.results.A.frames[]?.data.values]' 2>/dev/null | cut -c1-120)$(echo "$q" | jq -r '.results.A.error // empty' 2>/dev/null)"

# Live SQLite: a small database copied into the container. Grafana's own grafana.db cannot be used:
# it is on the plugin's default security block list.
DB="$SP/e2e.db"
rm -f "${DB:?}"
"${SQLITE3:-sqlite3}" "$DB" "CREATE TABLE t(v TEXT); INSERT INTO t VALUES('hello-from-sqlite');" && chmod 644 "$DB"
$P cp "$DB" gf-e2e-grafana:/var/lib/grafana/e2e.db
uid=$(create_ds '{"name":"e2e-sqlite","type":"frser-sqlite-datasource","access":"proxy","jsonData":{"path":"/var/lib/grafana/e2e.db","pathPrefix":"file:"}}')
health_check sqlite "$uid" ok
q=$(api -X POST "$BASE/api/ds/query" -d "{\"from\":\"now-1h\",\"to\":\"now\",\"queries\":[{\"refId\":\"A\",\"datasource\":{\"uid\":\"$uid\"},\"queryText\":\"SELECT v FROM t\",\"rawQueryText\":\"SELECT v FROM t\",\"timeColumns\":[]}]}")
echo "$q" | jq -e '.results.A.frames[0].data.values[0][0] == "hello-from-sqlite"' >/dev/null 2>&1
check "sqlite query SELECT v FROM t" $? "v=$(echo "$q" | jq -c '.results.A.frames[0].data.values[0][0]' 2>/dev/null)$(echo "$q" | jq -r '.results.A.error // empty' 2>/dev/null)"

proxied=$(api -w ' HTTP=%{http_code}' "$BASE/api/datasources/proxy/uid/${PROM}/api/health")
echo "$proxied" | grep -q '"database"' && echo "$proxied" | grep -q 'HTTP=200'
check "datasource proxy (ReverseProxy)" $? "$(echo "$proxied" | tr -d '\n ' | cut -c1-110)"

tduid=$(create_ds '{"name":"e2e-testdata","type":"grafana-testdata-datasource","access":"proxy"}')
q=$(api -X POST "$BASE/api/ds/query" -d "{\"from\":\"now-1h\",\"to\":\"now\",\"queries\":[{\"refId\":\"A\",\"datasource\":{\"uid\":\"${tduid}\"},\"scenarioId\":\"random_walk\",\"intervalMs\":60000,\"maxDataPoints\":60}]}")
echo "$q" | jq -e '.results.A.frames | length > 0' >/dev/null 2>&1
check "testdata query" $? "frames=$(echo "$q" | jq '.results.A.frames | length' 2>/dev/null)"
