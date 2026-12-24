"""Writes the dashboards that the image ships: Redis, PostgreSQL and server monitoring, and a viewer for JSON columns.

Usage: python3 msiipt/build/dashboards/make.py msiipt/provisioning/dashboards/msiipt
"""
import json
import os
import sys

OUT = sys.argv[1]
BLUE, ORANGE, PURPLE = "blue", "dark-orange", "purple"  # validated together for both themes


def steps(*pairs):
    return {"mode": "absolute", "steps": [{"color": c, "value": v} for c, v in pairs]}


def override(name, **props):
    names = {"width": "custom.width", "least": "custom.minWidth", "cell": "custom.cellOptions", "align": "custom.align", "stack": "custom.stacking"}
    return {"matcher": {"id": "byName", "options": name},
            "properties": [{"id": names.get(k, k), "value": v} for k, v in props.items()]}


def fixed(color):
    return {"mode": "fixed", "fixedColor": color}


BAR_CELL = {"type": "gauge", "mode": "basic", "valueDisplayMode": "text"}
TEXT_CELL = {"type": "color-text"}
# The text for an empty table would otherwise also fill every empty cell.
EMPTY_CELL = {"matcher": {"id": "byRegexp", "options": "/.*/"}, "properties": [{"id": "noValue", "value": "-"}]}


# A calculation on missing values gives NaN, which would be shown as such.
NOTHING = [{"type": "special", "options": {"match": "null+nan", "result": {"text": "-", "index": 9}}}]


class Board:
    """Places panels on Grafana's 24-column grid, section by section."""

    def __init__(self, ds):
        self.ds, self.panels, self.y, self.x, self.h, self.id = ds, [], 0, 0, 0, 0
        self.into = None

    def add(self, kind, title, w, h, targets=None, desc="", **more):
        if self.x + w > 24:
            self.y, self.x, self.h = self.y + self.h, 0, 0
        self.id += 1
        p = {"id": self.id, "type": kind, "title": title, "gridPos": {"x": self.x, "y": self.y, "w": w, "h": h}}
        if desc:
            p["description"] = desc
        if targets is not None:
            p["datasource"] = targets[0].get("datasource", self.ds)
            p["targets"] = targets
        p.update(more)
        self.x, self.h = self.x + w, max(self.h, h)
        (self.panels if self.into is None else self.into).append(p)
        return self.id

    def source(self, panel, targets):
        """Sets the queries of a panel that shares the data of a later one."""
        p = next(p for p in self.panels if p["id"] == panel)
        p.update(datasource=targets[0]["datasource"], targets=targets)

    def section(self, title, collapsed=False):
        self.y, self.x, self.h = self.y + self.h, 0, 0
        self.id += 1
        row = {"id": self.id, "type": "row", "title": title, "collapsed": collapsed, "panels": [],
               "gridPos": {"x": 0, "y": self.y, "w": 24, "h": 1}}
        self.panels.append(row)
        self.into = row["panels"] if collapsed else None
        self.y += 1

    # --- panel kinds
    def stat(self, title, w, h, targets, desc="", unit=None, field="", limits=None, color="text", spark=False,
             decimals=None, mappings=None, calc="lastNotNull", empty="-", size=32, **more):
        d = {"color": {"mode": "thresholds"}, "thresholds": limits or steps((color, None)), "noValue": empty}
        if unit:
            d["unit"] = unit
        if decimals is not None:
            d["decimals"] = decimals
        if mappings:
            d["mappings"] = mappings
        return self.add("stat", title, w, h, targets, desc, fieldConfig={"defaults": d, "overrides": []}, options={
            "reduceOptions": {"calcs": [calc], "fields": field, "values": False}, "colorMode": "value",
            "graphMode": "area" if spark else "none", "justifyMode": "center", "textMode": "value", "orientation": "auto",
            "wideLayout": True, "showPercentChange": False, "text": {"valueSize": size}}, **more)

    def gauge(self, title, w, h, targets, desc="", limits=None, unit="percent", field="", top=100, **more):
        return self.add("gauge", title, w, h, targets, desc, fieldConfig={"defaults": {
            "color": {"mode": "thresholds"}, "thresholds": limits, "unit": unit, "min": 0, "max": top, "decimals": 1, "noValue": "-",
            "mappings": NOTHING},
            "overrides": []}, options={"reduceOptions": {"calcs": ["last"], "fields": field, "values": False},
                                       "showThresholdLabels": False, "showThresholdMarkers": False, "orientation": "auto", "textMode": "value", "sparkline": False,
                                       "shape": "gauge", "barShape": "rounded", "barWidthFactor": 0.4, "endpointMarker": "none", "effects": {"gradient": False},
                                       "sizing": "auto", "minVizWidth": 75, "minVizHeight": 75, "text": {"valueSize": 26}}, **more)

    def bars(self, title, w, h, targets, desc="", unit="short", empty="표시할 항목이 없습니다", **more):
        return self.add("bargauge", title, w, h, targets, desc, fieldConfig={"defaults": {
            "color": fixed(BLUE), "unit": unit, "min": 0, "noValue": empty, "thresholds": steps((BLUE, None))}, "overrides": []},
            options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": True, "limit": 15}, "displayMode": "basic",
                     "orientation": "horizontal", "valueMode": "text", "namePlacement": "left", "showUnfilled": False,
                     "textMode": "value_and_name", "sizing": "manual", "minVizHeight": 16, "maxVizHeight": 22, "minVizWidth": 8,
                     "text": {"titleSize": 12, "valueSize": 13}}, **more)

    def table(self, title, w, h, targets, desc="", overrides=(), empty="표시할 항목이 없습니다", sort=None, **more):
        return self.add("table", title, w, h, targets, desc, fieldConfig={"defaults": {
            "color": fixed(BLUE), "custom": {"align": "auto", "cellOptions": {"type": "auto"}, "filterable": False, "inspect": False, "minWidth": 90},
            "noValue": empty, "thresholds": steps(("text", None))}, "overrides": [
                EMPTY_CELL, *overrides]},
            options={"showHeader": True, "cellHeight": "sm", "sortBy": [{"displayName": sort, "desc": True}] if sort else []}, **more)

    def lines(self, title, w, h, targets, series, desc="", unit="short", fill=12, **more):
        """series: [(field, label, color)]"""
        single = len(series) == 1
        return self.add("timeseries", title, w, h, targets, desc, fieldConfig={"defaults": {
            "unit": unit, "min": 0, "custom": {"drawStyle": "line", "lineInterpolation": "linear", "lineWidth": 2, "fillOpacity": fill if single else 0,
                                              "gradientMode": "opacity" if single else "none", "showPoints": "never", "spanNulls": True,
                                              "axisBorderShow": False, "axisSoftMin": 0}},
            "overrides": [override(f, displayName=l, color=fixed(c)) for f, l, c in series]},
            options={"legend": {"showLegend": not single, "displayMode": "list", "placement": "bottom", "calcs": []},
                     "tooltip": {"mode": "multi", "sort": "none"}}, **more)

    def text(self, w, h, markdown):
        return self.add("text", "", w, h, None, "", transparent=True, options={"mode": "markdown", "content": markdown})


def dashboard(uid, title, desc, tags, var, panels, help, **more):
    # Opens the text in the closed last row. The address names the dashboard by a variable, so that a copy opens its own text.
    link = {"type": "link", "title": "설정 방법", "tooltip": "", "icon": "question", "url": f"/d/${{__dashboard.uid}}?viewPanel={help}",
            "includeVars": True, "keepTime": True, "targetBlank": False, "asDropdown": False, "tags": []}
    return {"uid": uid, "title": title, "description": desc, "tags": tags, "schemaVersion": 42, "version": 1, "editable": True,
            "graphTooltip": 1, "timezone": "browser", "annotations": {"list": []}, "links": [link],
            "templating": {"list": [var]}, "panels": panels, **more}


def ds_variable(name, label, plugin):
    return {"name": name, "label": label, "type": "datasource", "query": plugin, "refresh": 1, "regex": "",
            "multi": False, "includeAll": False, "current": {}, "options": [], "hide": 0}


def only(*names):
    return {"id": "filterFieldsByName", "options": {"include": {"names": list(names)}}}


# ------------------------------------------------------------------------------------------------ Redis
RDS = {"type": "redis-datasource", "uid": "${redis}"}
# One request every two seconds feeds all the tiles and live charts.
FIELDS = """redis_version uptime_in_seconds connected_clients blocked_clients used_memory used_memory_rss maxmemory
    instantaneous_ops_per_sec instantaneous_input_kbps instantaneous_output_kbps keyspace_hits keyspace_misses evicted_keys rejected_connections
    role rdb_last_bgsave_status rdb_last_save_time rdb_changes_since_last_save aof_enabled used_cpu_sys used_cpu_user"""


def live_info():
    return [{"refId": "A", "datasource": RDS, "type": "command", "command": "info", "section": "default", "query": "", "field": " ".join(FIELDS.split()),
             "streaming": True, "streamingInterval": 2000, "streamingCapacity": 1800, "streamingDataType": "TimeSeries"}]


def polled(command, seconds=3, **more):
    """The current answer, replaced every few seconds."""
    return [{"refId": "A", "datasource": RDS, "type": "command", "command": command, "query": "", **more,
             "streaming": True, "streamingInterval": seconds * 1000, "streamingDataType": "DataFrame"}]


def shared(panel):
    return [{"refId": "A", "datasource": {"type": "datasource", "uid": "-- Dashboard --"}, "panelId": panel}]


def binary(alias, left, operator, right):
    side = lambda v: {"fixed": v} if v.isdigit() else {"matcher": {"id": "byName", "options": v}}
    return {"id": "calculateField", "options": {"mode": "binary", "alias": alias, "binary": {"left": side(left), "operator": operator, "right": side(right)}}}


def rate(counters, most):
    """The increase per second of counters that only ever grow, for each of {label: [fields]}, between two answers.

    The standard deviation of two values is half their distance, so the quotient of two of them is a slope. Unlike the moving
    average it starts afresh after a gap. `most` is more than Redis can do: such a jump means that the counters started again
    or belong to another server, and that answer is left out.
    """
    fields = [f for l in counters.values() for f in l]
    apart = lambda f: {"id": "calculateField", "options": {"mode": "windowFunctions", "alias": f"Δ {f}", "window": {
        "reducer": "stdDev", "windowAlignment": "trailing", "windowSizeMode": "fixed", "windowSize": 2, "field": f}}}
    out = [only("#time", "uptime_in_seconds", *fields), numbers(*fields), apart("#time"),
           # Nothing divided by nothing is no number: that keeps an outage from looking like a rate of 0.
           binary("answered", "uptime_in_seconds", "/", "uptime_in_seconds"), binary("seconds", "Δ #time", "/", "1000"), binary("divisor", "seconds", "*", "answered")]
    for label, (first, *others) in counters.items():
        out.append(apart(first))
        total = f"Δ {first}"
        for f in others:
            out += [apart(f), binary(f"{total} + {f}", total, "+", f"Δ {f}")]
            total = f"{total} + {f}"
        out.append(binary(label, total, "/", "divisor"))
    return out + [only("#time", *counters), {"id": "filterByValue", "options": {"type": "exclude", "match": "any", "filters": [
        {"fieldName": l, "config": {"id": "greater", "options": {"value": most}}} for l in counters]}}]


def columns(*names, drop=()):
    """names: [(field, label)] in display order"""
    return {"id": "organize", "options": {"excludeByName": {n: True for n in drop}, "indexByName": {f: i for i, (f, _) in enumerate(names)},
                                          "renameByName": dict(names)}}


def values(mapping):
    return [{"type": "value", "options": {k: {"text": t, "index": i, **({"color": c} if c else {})} for i, (k, (t, c)) in enumerate(mapping.items())}}]


# INFO answers one field per database or replica, such as db0 = "keys=12,expires=3,avg_ttl=0". These make a row of each.
FIELD_ROWS = {"id": "reduce", "options": {"mode": "seriesToRows", "reducers": ["last"]}}
KEY_VALUES = {"id": "extractFields", "options": {"source": "Last", "format": "kvp", "replace": False, "keepTime": False}}


def matching(pattern):
    return {"id": "filterFieldsByName", "options": {"include": {"pattern": pattern}}}


def numbers(*names):
    return {"id": "convertFieldType", "options": {"conversions": [{"targetField": n, "destinationType": "number"} for n in names]}}


KEYSPACE = [FIELD_ROWS, KEY_VALUES, numbers("keys", "expires", "avg_ttl")]


def redis():
    b = Board(RDS)
    # Numbered first, because the tiles above them read their data.
    live = Board(RDS)
    live.id = 100
    live.y = 11
    # One core is 100 %; ten of them are beyond any Redis, and so are ten million lookups per second.
    cpu = rate({"CPU 사용률": ["used_cpu_sys", "used_cpu_user"]}, 10)
    src = live.lines("CPU 사용률", 8, 7, live_info(), [("CPU 사용률", "CPU 사용률", BLUE)],
                     "CPU 코어 1개를 100%로 계산한 Redis 프로세스의 사용률입니다. RDB/AOF 저장용 child 프로세스의 CPU는 포함하지 않습니다.", "percentunit", transformations=cpu)
    live.lines("메모리", 8, 7, shared(src), [("used_memory", "Used", BLUE), ("used_memory_rss", "RSS", ORANGE)],
               "Used는 Redis가 할당한 메모리, RSS는 OS에서 실제로 점유한 메모리입니다. RSS가 Used보다 계속 많이 크면 Fragmentation을 의심해 보세요.",
               "bytes", transformations=[only("#time", "used_memory", "used_memory_rss"), numbers("used_memory", "used_memory_rss")])
    live.lines("Ops/sec", 8, 7, shared(src), [("instantaneous_ops_per_sec", "Ops/sec", BLUE)],
               "초당 처리한 Command 수입니다.", "short", transformations=[only("#time", "instantaneous_ops_per_sec"), numbers("instantaneous_ops_per_sec")])
    live.lines("Clients", 8, 7, shared(src), [("connected_clients", "Connected", BLUE), ("blocked_clients", "Blocked", ORANGE)],
               "Connected는 접속 중인 Client 수, Blocked는 BLPOP 같은 Blocking Command로 대기 중인 Client 수입니다.", "short",
               transformations=[only("#time", "connected_clients", "blocked_clients"), numbers("connected_clients", "blocked_clients")])
    live.lines("Network", 8, 7, shared(src), [("instantaneous_input_kbps", "In", BLUE), ("instantaneous_output_kbps", "Out", ORANGE)],
               "Redis가 초당 주고받는 데이터 양입니다.", "KBs", transformations=[only("#time", "instantaneous_input_kbps", "instantaneous_output_kbps"), numbers("instantaneous_input_kbps", "instantaneous_output_kbps")])
    live.lines("Hits / Misses per sec", 8, 7, shared(src), [("Hits", "Hits", BLUE), ("Misses", "Misses", ORANGE)],
               "초당 Key 조회 결과입니다. Misses가 갑자기 늘면 캐시가 비워졌거나 TTL이 짧은지 확인하세요.", "short",
               transformations=rate({"Hits": ["keyspace_hits"], "Misses": ["keyspace_misses"]}, 10_000_000))
    for p in live.panels:
        p["fieldConfig"]["defaults"]["custom"]["spanNulls"] = False

    # The last answer counts even if it is empty: a tile must not go on showing old values while Redis is away.
    tile = lambda *a, **more: b.stat(*a, **{"calc": "last", **more})
    role = values({"master": ("Master", None), "slave": ("Replica", None)})
    tile("버전", 6, 3, shared(src), field="/^redis_version$/", desc="Redis 서버 버전입니다. '연결 안 됨'으로 나오면 화면 위쪽의 '설정 방법'을 확인하세요.", empty="연결 안 됨")
    tile("Uptime", 6, 3, shared(src), field="/^uptime_in_seconds$/", unit="dtdurations", desc="Redis가 시작된 후 경과한 시간입니다. 갑자기 짧아졌다면 재시작된 것입니다.")
    tile("Role", 6, 3, shared(src), field="/^role$/", mappings=role, desc="Master인지 Replica인지 보여 줍니다. 연결된 Replica는 아래 'Replica' 표에 있습니다.")
    keys_tile = tile("전체 Key 수", 6, 3, None, field="/^keys$/", calc="sum", unit="short", empty="0", desc="모든 DB의 Key 수를 합한 값입니다.", transformations=KEYSPACE)
    b.gauge("CPU 사용률", 6, 4, shared(src), "CPU 코어 1개를 100%로 계산한 최근 2초간의 사용률입니다. Redis는 Command를 단일 스레드로 처리하므로 100%에 가까우면 한계에 도달한 것입니다. io-threads를 켜면 100%를 넘을 수 있습니다.",
            limits=steps(("green", None), ("orange", 0.7), ("red", 0.9)), unit="percentunit", top=1, field="/^CPU 사용률$/", transformations=cpu)
    tile("메모리 사용량", 6, 4, shared(src), field="/^used_memory$/", unit="bytes", decimals=1, desc="Redis가 할당한 메모리(used_memory)입니다.")
    tile("Ops/sec", 6, 4, shared(src), field="/^instantaneous_ops_per_sec$/", unit="short", decimals=0, desc="현재 초당 처리하는 Command 수입니다.")
    b.gauge("Hit Rate", 6, 4, shared(src), "조회한 Key가 Redis에 있었던 비율로, 서버 시작 이후 누적값입니다. 최근 추이는 'Hits / Misses per sec' 그래프에서 확인하세요.",
            limits=steps((BLUE, None)), unit="percentunit", top=1, field="/^Hit Rate$/", transformations=[
                only("keyspace_hits", "keyspace_misses"),
                binary("Lookups", "keyspace_hits", "+", "keyspace_misses"), binary("Hit Rate", "keyspace_hits", "/", "Lookups")])
    tile("Client 수", 6, 3, shared(src), field="/^connected_clients$/", unit="short", decimals=0, desc="현재 접속 중인 Client 수입니다.")
    tile("Max Memory", 6, 3, shared(src), field="/^maxmemory$/", unit="bytes", mappings=values({"0": ("제한 없음", None)}),
           desc="maxmemory 설정값입니다. 사용량이 이 값에 도달하면 maxmemory-policy에 따라 Key를 삭제하거나 쓰기를 거부합니다.")
    tile("Evicted Keys", 6, 3, shared(src), field="/^evicted_keys$/", unit="short", desc="maxmemory에 도달해 삭제된 Key 수로, 서버 시작 이후 누적값입니다. 계속 늘면 메모리가 부족한 것입니다.")
    tile("Rejected Conn.", 6, 3, shared(src), field="/^rejected_connections$/", unit="short", limits=steps(("text", None), ("orange", 1)),
           desc="maxclients를 초과해 거부된 Connection 수로, 서버 시작 이후 누적값입니다. 정상이라면 0입니다.")

    b.section("실시간 (화면을 연 시점부터 2초 간격으로 표시)")
    b.panels += live.panels
    b.y, b.x, b.h = live.y + live.h, 0, 0

    b.section("Command")
    b.table("Command 통계", 12, 10, polled("info", section="commandstats"), "서버 시작 이후 Command별 누적 통계입니다. 총 소요 시간이 큰 Command일수록 Redis를 많이 사용한 것입니다.",
            sort="총 소요 시간", overrides=[
                override("Command", least=90), override("총 소요 시간", unit="µs", cell=BAR_CELL, min=0, least=95), override("Calls", unit="short", width=70),
                override("평균", unit="µs", width=80), override("Failed", width=60, unit="short")],
            transformations=[columns(("Command", "Command"), ("Usec", "총 소요 시간"), ("Calls", "Calls"), ("Usec_per_call", "평균"), ("FailedCalls", "Failed"),
                                     drop=("RejectedCalls", "CallsMaster"))])
    b.table("Slow Log", 12, 10, polled("slowlogGet", size=100),
            "slowlog-log-slower-than(기본 10ms)보다 오래 걸린 최근 Command입니다. KEYS처럼 전체 Key를 조회하는 Command가 자주 보이면 개선이 필요합니다.",
            empty="기록된 Slow Log가 없습니다", overrides=[override("시각", width=155, unit="dateTimeAsIso"), override("소요 시간", width=85, unit="µs")],
            transformations=[columns(("Timestamp", "시각"), ("Duration", "소요 시간"), ("Command", "Command"), drop=("Id",))])

    # CLIENT LIST takes Redis longer the more clients there are (about 1 ms for 1,000 and 10 ms for 10,000), and nothing else runs
    # meanwhile: hence not as often as the others. A row that somebody closes asks for nothing.
    b.section("Clients")
    # Both tables ask for themselves: a panel that shares the data of another one keeps it alive after the row is closed.
    b.table("Client 목록", 16, 10, polled("clientList", 5), "현재 접속 중인 Client 목록으로, 5초마다 갱신됩니다. Grafana가 연 Connection도 포함됩니다. Client가 수천 개를 넘으면 Redis에 부담이 될 수 있으니 이 섹션을 접어 두세요. 접으면 조회하지 않습니다.",
            sort="Idle", overrides=[
                override("주소", width=160), override("Name", least=85), override("DB", width=45), override("접속 시간", unit="s", width=85, decimals=1),
                override("Idle", unit="s", width=85, decimals=1), override("Last Command", least=110)],
            transformations=[only("addr", "name", "db", "age", "idle", "cmd"),
                             columns(("addr", "주소"), ("name", "Name"), ("db", "DB"), ("age", "접속 시간"), ("idle", "Idle"), ("cmd", "Last Command"))])
    b.table("IP별 Client 수", 8, 10, polled("clientList", 5), "Client를 IP별로 집계한 값입니다. Client 수가 계속 늘 때 어느 서버에서 Connection을 닫지 않는지 찾을 수 있습니다.", sort="Client 수",
            overrides=[override("IP", least=110), override("Client 수", unit="short", cell=BAR_CELL, min=0, least=95)],
            transformations=[{"id": "extractFields", "options": {"source": "addr", "format": "regexp", "regExp": "/^(?<IP>.*):\\d+$/", "replace": False, "keepTime": False}},
                             {"id": "groupBy", "options": {"fields": {"IP": {"operation": "groupby", "aggregations": []}, "addr": {"operation": "aggregate", "aggregations": ["count"]}}}},
                             columns(("IP", "IP"), ("addr (count)", "Client 수"))])

    b.section("Keyspace / Persistence / Replication")
    keys = b.table("DB별 Key", 12, 6, polled("info", section="keyspace"), "Expires는 TTL이 설정된 Key 수입니다. TTL이 없는 Key만 계속 늘면 메모리가 부족해질 수 있습니다.", empty="Key가 없습니다", overrides=[
        override("DB", width=50), override("Keys", unit="short", least=60), override("Expires", unit="short", least=68), override("평균 TTL", unit="ms", decimals=1, width=95, mappings=values({"0": ("-", None)}))],
            transformations=KEYSPACE + [columns(("Field", "DB"), ("keys", "Keys"), ("expires", "Expires"), ("avg_ttl", "평균 TTL"), drop=("Last", "subexpiry"))])
    b.source(keys_tile, shared(keys))
    repl = b.table("Replica", 12, 6, polled("info", section="replication"), "이 서버에 연결된 Replica 목록입니다. Lag이 계속 커지면 복제가 지연되고 있는 것입니다.", empty="연결된 Replica가 없습니다",
            overrides=[override("Name", width=80), override("Port", width=65), override("State", width=110), override("Lag", width=80, unit="s", align="right")],
            transformations=[matching("^slave\\d+$"), FIELD_ROWS, KEY_VALUES, numbers("lag"), only("Field", "ip", "port", "state", "lag"),
                             columns(("Field", "Name"), ("ip", "IP"), ("port", "Port"), ("state", "State"), ("lag", "Lag"))])
    tile("RDB 저장 상태", 6, 3, shared(src), size=22, field="/^rdb_last_bgsave_status$/", mappings=values({"ok": ("정상", None), "err": ("실패", "red")}),
           desc="마지막 RDB 저장(BGSAVE) 결과입니다. 실패했다면 디스크 공간과 권한을 확인하세요.")
    tile("마지막 RDB 저장", 6, 3, shared(src), size=22, field="/^저장 시각$/", unit="dateTimeFromNow", mappings=values({"0": ("-", None)}) + NOTHING, transformations=[only("rdb_last_save_time"), binary("저장 시각", "rdb_last_save_time", "*", "1000")],
           desc="마지막으로 RDB 파일을 저장한 시점입니다.")
    b.table("Master 연결", 12, 6, shared(repl), "연결한 서버가 Replica일 때만 표시됩니다. Sentinel로 연결하면 항상 Master에 연결되므로 비어 있습니다.", empty="현재 서버가 Master입니다", overrides=[
        override("항목", mappings=values({"master_host": ("Host", None), "master_port": ("Port", None), "master_link_status": ("Link Status", None),
                                        "master_last_io_seconds_ago": ("마지막 통신 (초 전)", None),
                                        "master_link_down_since_seconds": ("Link Down (초)", None)})),
        override("값", mappings=values({"up": ("Up", None), "down": ("Down", "red")}), cell=TEXT_CELL)],
            transformations=[matching("^master_(host|port|link_status|last_io_seconds_ago|link_down_since_seconds)$"), FIELD_ROWS, columns(("Field", "항목"), ("Last", "값"))])
    b.y, b.x, b.h = b.y + 3, 0, 3
    tile("저장 이후 변경", 6, 3, shared(src), size=22, field="/^rdb_changes_since_last_save$/", unit="short", desc="마지막 RDB 저장 이후 변경된 횟수입니다. AOF가 꺼져 있으면 장애 시 유실될 수 있는 양입니다.")
    tile("AOF", 6, 3, shared(src), size=22, field="/^aof_enabled$/", mappings=values({"0": ("Off", None), "1": ("On", None)}),
           desc="모든 쓰기를 파일에 기록하는 기능입니다. 켜져 있으면 장애가 나도 데이터 유실이 거의 없습니다.")

    b.section("설정 방법", collapsed=True)
    help = b.text(24, 15, REDIS_HELP)
    return dashboard("redis-monitoring", "Redis 모니터링", "Redis 서버 1대의 상태를 실시간으로 보여 줍니다. 연결 정보는 docker-compose.yml의 REDIS_URL로 설정합니다.",
                     ["redis", "모니터링"], ds_variable("redis", "Redis", "redis-datasource"), b.panels, help, time={"from": "now-5m", "to": "now"}, refresh="")


REDIS_HELP = """#### Redis 연결 설정
`docker-compose.yml`에 주소를 입력하고 `podman compose up -d`를 다시 실행합니다.

```yaml
    environment:
      REDIS_URL: redis://10.0.0.5:6379
      REDIS_PASSWORD: '비밀번호'      # 비밀번호가 없으면 이 줄은 삭제
```

비밀번호에 `$`가 있으면 `$$`로 입력합니다.

#### Sentinel 연결 설정
Sentinel 주소를 쉼표로 구분해 입력합니다. Failover로 Master가 바뀌면 새 Master에 자동으로 연결됩니다.

```yaml
    environment:
      REDIS_CLIENT: sentinel
      REDIS_URL: 10.0.0.5:26379,10.0.0.6:26379,10.0.0.7:26379
      REDIS_SENTINEL_NAME: mymaster
      REDIS_PASSWORD: '비밀번호'
```

#### Redis가 여러 대인 경우
**Connections → Data sources**(연결 → 데이터 소스)에서 Redis를 추가한 뒤, 화면 위쪽 목록에서 선택하세요.

#### Redis 부하
화면을 열어 둔 사용자 1명당 초당 Command 2개 정도를 보냅니다. Client가 1,000개일 때 Redis 처리 시간의 0.1% 미만입니다. Client가 수천 개를 넘으면 **Clients** 섹션을 접어 두세요. 접으면 가장 무거운 `CLIENT LIST`를 보내지 않습니다."""

# ------------------------------------------------------------------------------------------------ PostgreSQL
PDS = {"type": "grafana-postgresql-datasource", "uid": "${postgres}"}
# Every query of the dashboard starts with this unused name, so that the dashboard can leave itself out of what it shows. The data source
# removes comments, and PostgreSQL only keeps the start of long queries.
MARK = "with this_dashboard as (select 1)"
MINE = "with this_dashboard as%"
# backend_type is empty for the sessions of others when the account may not see them; those still count as connections. Read through JSON,
# because naming the column fails before version 10, which had neither it nor the role below.
CLIENTS = "datid is not null and usesysid is not null and coalesce(to_jsonb({0}) ->> 'backend_type', 'client backend') = 'client backend'"
MAY_SEE = """coalesce((select pg_has_role(oid, 'usage') from pg_roles where rolname = 'pg_read_all_stats'), (select rolsuper from pg_roles where rolname = current_user))"""
ALL_CLIENTS = CLIENTS.format("pg_stat_activity")
OTHERS = f"coalesce(query, '') not like '{MINE}'"
ONE_LINE = "left(regexp_replace({0}.query, '\\s+', ' ', 'g'), 500)"
STATE = f"""case when query like '{MINE}' then '이 대시보드' when state = 'active' then 'Active' when state = 'idle' then 'Idle'
    when state like 'idle in transaction%' then 'Idle in Transaction' else coalesce(state, '권한 필요') end"""


def sql(q):
    q = " ".join(q.split())
    q = f"{MARK}, {q[5:]}" if q.startswith("with ") else f"{MARK} {q}"
    return [{"refId": "A", "datasource": PDS, "format": "table", "rawQuery": True, "editorMode": "code", "rawSql": q}]


# Tables that somebody has locked, or waits to lock, for work such as ALTER TABLE. Asking for their size would wait for the end of that work.
LOCKED = """locked as (select coalesce(i.indrelid, l.relation) as relid from pg_locks l left join pg_index i on i.indexrelid = l.relation
          where l.mode = 'AccessExclusiveLock' and l.database = (select oid from pg_database where datname = current_database()))"""


TABLE = "concat(nullif({0}schemaname, 'public') || '.', {0}relname)"


def size(function, table="relid", what="relid"):
    return f"case when {table} not in (select l.relid from locked l where l.relid is not null) then {function}({what}) end"


def activity(what, where):
    """A number that needs the right to see the sessions of others; -1 without it."""
    return sql(f"select case when {MAY_SEE} then {what} else -1 end as value from pg_stat_activity where {where} and {ALL_CLIENTS} and {OTHERS}")


def postgres():
    b = Board(PDS)
    need = {"mappings": values({"-1": ("권한 필요", None)})}
    b.stat("버전", 6, 3, sql("select split_part(current_setting('server_version'), ' ', 1) as version"), field="/^version$/", desc="PostgreSQL 서버 버전입니다.")
    b.stat("Uptime", 6, 3, sql("select extract(epoch from now() - pg_postmaster_start_time())::bigint as uptime"), unit="dtdurations",
           desc="PostgreSQL이 시작된 후 경과한 시간입니다. 갑자기 짧아졌다면 재시작된 것입니다.")
    b.stat("DB 전체 크기", 6, 3, sql("select sum(pg_database_size(oid)) as size from pg_database where has_database_privilege(oid, 'connect')"), unit="bytes",
           desc="모든 데이터베이스를 합한 크기입니다.")
    b.stat("Deadlocks", 6, 3, sql("select sum(deadlocks) as value from pg_stat_database"), unit="short",
           desc="Deadlock이 발생한 횟수로, 통계 초기화 이후 누적값입니다. 계속 늘면 애플리케이션에서 Lock을 잡는 순서를 점검하세요.")
    b.gauge("Connection 사용률", 6, 4, sql(f"select 100.0 * count(*) / current_setting('max_connections')::int as used from pg_stat_activity where {ALL_CLIENTS}"),
            "max_connections 대비 현재 사용 중인 Connection 비율입니다. 100%가 되면 새 Connection이 거부됩니다.",
            limits=steps(("green", None), ("orange", 70), ("red", 90)))
    b.gauge("Cache Hit Ratio", 6, 4, sql("select 100.0 * sum(blks_hit) / nullif(sum(blks_hit) + sum(blks_read), 0) as hit from pg_stat_database"),
            "디스크를 읽지 않고 shared_buffers에서 바로 읽은 비율입니다. 보통 99% 안팎이며, 90%보다 낮으면 shared_buffers가 부족하거나 대량 조회가 많은 것입니다.",
            limits=steps(("red", None), ("orange", 80), ("green", 90)))
    b.gauge("Transaction ID 사용률", 6, 4, sql("select 100.0 * max(age(datfrozenxid)) / 2147483647 as used from pg_database"),
            "Transaction ID Wraparound까지 사용한 비율입니다. Autovacuum이 실행되면 다시 내려갑니다. 50%를 넘어 계속 오르면 VACUUM이 밀린 것입니다.",
            limits=steps(("green", None), ("orange", 50), ("red", 75)))
    b.stat("TPS", 6, 4, sql(TPS), unit="short", decimals=1, desc="현재 초당 처리하는 Transaction 수입니다. 새로고침할 때마다 2초간 측정해 계산합니다.")
    b.stat("실행 중인 쿼리", 6, 3, activity("count(*)", "state = 'active'"), **need, desc="현재 실행 중인 쿼리 수입니다. 이 대시보드의 쿼리는 제외했습니다.")
    b.stat("최장 실행 시간", 6, 3, activity("coalesce(max(greatest(extract(epoch from clock_timestamp() - query_start), 0)), 0)", "state = 'active'"),
           **need, unit="s", decimals=1, limits=steps(("text", None), ("orange", 60), ("red", 300)), desc="실행 중인 쿼리 중 가장 오래 실행된 쿼리의 실행 시간입니다. 1분을 넘으면 주황색, 5분을 넘으면 빨간색으로 표시됩니다.")
    b.stat("Idle in Transaction", 6, 3, activity("count(*)", "state like 'idle in transaction%' and now() - state_change > interval '1 minute'"), **need,
           limits=steps(("text", None), ("orange", 1), ("red", 5)), desc="Transaction을 열어 둔 채 1분 넘게 아무 작업도 하지 않는 Session 수입니다. Lock을 잡고 있을 수 있으므로 0이 바람직합니다.")
    b.stat("Lock 대기", 6, 3, activity("count(*)", "wait_event_type = 'Lock'"), **need, limits=steps(("text", None), ("orange", 1), ("red", 5)),
           desc="다른 Session이 잡은 Lock이 풀리기를 기다리는 쿼리 수입니다.")

    b.section("Query / Connection")
    b.table("실행 중인 쿼리", 24, 9, sql(f"""
        select a.pid as "PID", greatest(extract(epoch from clock_timestamp() - a.query_start), 0) as "실행 시간", {STATE} as "상태", a.datname as "DB", a.usename as "User",
          {ONE_LINE.format('a')} as "쿼리", concat_ws(': ', a.wait_event_type, a.wait_event) as "Wait Event", a.application_name as "Application", coalesce(host(a.client_addr), 'local') as "Client 주소"
        from pg_stat_activity a where a.state <> 'idle' and {CLIENTS.format('a')} and {OTHERS}
        union all select null, null, null, null, null, '이 DB 계정은 다른 Session의 쿼리를 조회할 권한이 없습니다. 화면 위쪽의 "설정 방법"을 확인하세요.', null, null, null where not {MAY_SEE}
        order by 2 desc nulls last limit 50"""),
            "오래 실행된 순서로 표시합니다. Idle Session과 이 대시보드의 쿼리는 제외했습니다. Application은 접속한 프로그램이 설정한 application_name이며, PostgreSQL이 영문만 지원하므로 한글로 설정하면 ???로 표시됩니다.", empty="실행 중인 쿼리가 없습니다", overrides=[
                override("PID", width=70, align="left"), override("상태", width=130), override("DB", width=95), override("User", width=95), override("쿼리", least=280),
                override("Wait Event", width=140), override("Application", width=180), override("Client 주소", width=110),
                override("실행 시간", width=85, unit="s", decimals=1, cell=TEXT_CELL, color={"mode": "thresholds"}, thresholds=steps(("text", None), ("orange", 60), ("red", 300)))])
    b.table("Lock 대기 쿼리", 24, 6, sql(f"""
        select w.pid as "대기 PID", w.usename as "User", greatest(extract(epoch from clock_timestamp() - w.query_start), 0) as "대기 시간", {ONE_LINE.format('w')} as "대기 중인 쿼리",
          h.pid as "Blocking PID", h.usename as "Blocking User", {ONE_LINE.format('h')} as "Blocking Session의 마지막 쿼리"
        from pg_stat_activity w cross join lateral unnest(pg_blocking_pids(w.pid)) as p(pid) join pg_stat_activity h on h.pid = p.pid
        where w.wait_event_type = 'Lock' order by 3 desc limit 50"""),
            "왼쪽 쿼리가 오른쪽 Session이 잡은 Lock을 기다리고 있습니다. 오른쪽 Session의 Transaction이 끝나야 실행됩니다.", empty="Lock을 기다리는 쿼리가 없습니다", overrides=[
                override("대기 PID", width=95, align="left"), override("User", width=95), override("대기 중인 쿼리", least=170), override("Blocking Session의 마지막 쿼리", least=170),
                override("대기 시간", width=90, unit="s", decimals=1, cell=TEXT_CELL, color={"mode": "thresholds"}, thresholds=steps(("text", None), ("orange", 60), ("red", 300))),
                override("Blocking PID", width=105, align="left"), override("Blocking User", width=110)])
    b.bars("상태별 Connection", 8, 7, sql(f"select {STATE} as name, count(*) as value from pg_stat_activity where {ALL_CLIENTS} group by 1 order by 2 desc"),
           "현재 Connection을 상태별로 집계한 값입니다. '이 대시보드'는 Grafana가 이 화면을 조회하려고 연 Connection입니다.")
    b.bars("DB별 Connection", 8, 7, sql(f"select datname as name, count(*) as value from pg_stat_activity where {ALL_CLIENTS} group by 1 order by 2 desc limit 15"))
    b.bars("User별 Connection", 8, 7, sql(f"select usename as name, count(*) as value from pg_stat_activity where {ALL_CLIENTS} group by 1 order by 2 desc limit 15"))

    b.section("용량")
    b.bars("DB별 크기", 8, 10, sql("select datname as name, pg_database_size(oid) as value from pg_database where not datistemplate and has_database_privilege(oid, 'connect') order by 2 desc limit 15"), unit="bytes")
    b.table("큰 테이블", 16, 10, sql(f"""
        with {LOCKED} select {TABLE.format("")} as "테이블", {size("pg_total_relation_size")} as "전체 크기", {size("pg_indexes_size")} as "Index 크기", n_live_tup as "Row 수 (추정)"
        from pg_stat_user_tables order by 2 desc nulls last limit 20"""), "현재 연결된 DB의 테이블만 표시합니다. 크기가 '-'이면 ALTER TABLE 같은 작업으로 테이블에 Lock이 걸린 상태입니다.", empty="테이블이 없습니다", overrides=[
            override("테이블", least=160), override("전체 크기", unit="bytes", cell=BAR_CELL, min=0, least=130), override("Index 크기", unit="bytes", width=95), override("Row 수 (추정)", unit="short", width=100)])

    b.section("테이블 / Index 점검 (현재 연결된 DB 기준)")
    b.table("Dead Tuple이 많은 테이블", 12, 9, sql(f"""
        select {TABLE.format("")} as "테이블", n_dead_tup as "Dead Tuple", 100.0 * n_dead_tup / nullif(n_live_tup + n_dead_tup, 0) as "비율",
          greatest(last_vacuum, last_autovacuum) as "마지막 VACUUM"
        from pg_stat_user_tables where n_dead_tup > 0 order by 2 desc limit 15"""), "UPDATE나 DELETE로 생긴 Dead Tuple은 VACUUM이 실행될 때까지 공간을 차지합니다. 비율이 20%를 넘고 마지막 VACUUM이 오래됐다면 확인이 필요합니다.",
            empty="Dead Tuple이 있는 테이블이 없습니다", overrides=[override("테이블", least=130), override("Dead Tuple", unit="short", width=92), override("마지막 VACUUM", width=142, unit="time:YYYY-MM-DD HH:mm"),
                override("비율", unit="percent", decimals=1, width=60, cell=TEXT_CELL, color={"mode": "thresholds"}, thresholds=steps(("text", None), ("orange", 20), ("red", 50)))])
    b.table("Seq Scan이 많은 테이블", 12, 9, sql(f"""
        select {TABLE.format("")} as "테이블", seq_tup_read as "읽은 Row", seq_scan as "Seq Scan", coalesce(idx_scan, 0) as "Index Scan", n_live_tup as "Row 수"
        from pg_stat_user_tables where n_live_tup > 10000 and seq_scan > 0 order by 2 desc limit 15"""), "Row가 1만 건이 넘는 테이블 중 Seq Scan으로 많이 읽은 테이블입니다. Seq Scan이 많으면 Index 추가를 검토하세요.",
            empty="해당하는 테이블이 없습니다", overrides=[override("테이블", least=115), override("읽은 Row", unit="short", width=74), override("Seq Scan", unit="short", width=78),
                override("Index Scan", unit="short", width=88), override("Row 수", unit="short", width=65)])
    b.table("사용되지 않는 Index", 12, 8, sql(f"""
        with {LOCKED} select {TABLE.format("s.")} as "테이블", s.indexrelname as "Index", {size("pg_relation_size", "s.relid", "s.indexrelid")} as "크기"
        from pg_stat_user_indexes s join pg_index i using (indexrelid) where s.idx_scan = 0 and not i.indisunique order by 3 desc nulls last limit 15"""),
            "통계 초기화 이후 한 번도 사용되지 않은 Index입니다. Unique Index는 제외했습니다. 디스크를 차지하고 쓰기 성능을 떨어뜨리므로 필요한지 확인하세요.",
            empty="사용되지 않는 Index가 없습니다", overrides=[override("크기", unit="bytes", width=85)])
    b.table("DB별 누적 통계", 12, 8, sql("""
        select datname as "DB", xact_commit as "Commit", xact_rollback as "Rollback", 100.0 * blks_hit / nullif(blks_hit + blks_read, 0) as "Hit Ratio", deadlocks as "Deadlock", temp_bytes as "Temp 파일"
        from pg_stat_database where datname is not null and datname not like 'template_' order by 2 desc limit 20"""), "통계 초기화 이후 누적값입니다. Temp 파일이 크면 정렬이나 Hash 작업에 work_mem이 부족했던 것입니다.", overrides=[
            override("Commit", unit="short", width=68), override("Rollback", unit="short", width=76), override("Hit Ratio", unit="percent", decimals=1, width=82),
            override("Deadlock", unit="short", width=82), override("Temp 파일", unit="bytes", width=84)])

    b.section("Replication", collapsed=True)
    b.table("Replica", 24, 6, sql(f"""
        with doc as (select query_to_xml('select ' || case when current_setting('server_version_num')::int >= 100000
            then 'case when pg_is_in_recovery() then pg_last_wal_receive_lsn() else pg_current_wal_lsn() end'
            else 'case when pg_is_in_recovery() then pg_last_xlog_receive_location() else pg_current_xlog_location() end' end || ' as n', true, false, '') as x)
        select application_name as "이름", host(client_addr) as "주소", state as "상태", sync_state as "Sync",
          (xpath('//n/text()', x))[1]::text::pg_lsn - coalesce(to_jsonb(r) ->> 'replay_lsn', to_jsonb(r) ->> 'replay_location')::pg_lsn as "Lag (크기)",
          extract(epoch from (to_jsonb(r) ->> 'replay_lag')::interval) as "Lag (시간)"
        from doc, pg_stat_replication r"""), "이 서버에 연결된 Replica 목록입니다.", empty="연결된 Replica가 없습니다", overrides=[override("Lag (크기)", unit="bytes"), override("Lag (시간)", unit="s", decimals=2)])

    b.section("Slow Query", collapsed=True)
    b.table("누적 실행 시간 상위 쿼리", 24, 10, sql(SLOW), "통계 초기화 이후 누적 실행 시간이 긴 순서입니다.", empty="pg_stat_statements가 설치되어 있지 않습니다. 화면 위쪽의 '설정 방법'을 확인하세요.", overrides=[
            override("쿼리", least=320), override("Calls", unit="short", width=75), override("총 시간", unit="ms", decimals=1, width=95), override("평균 시간", unit="ms", decimals=1, width=95),
            override("최대 시간", unit="ms", decimals=1, width=95), override("Rows", unit="short", width=75)])

    b.section("주요 설정", collapsed=True)
    b.table("서버 설정", 24, 13, sql("""
        select name as "이름", current_setting(name) as "값", case source when 'default' then '기본값' else '변경됨' end as "구분"
        from pg_settings where name in ('max_connections', 'shared_buffers', 'effective_cache_size', 'work_mem', 'maintenance_work_mem', 'max_wal_size', 'checkpoint_timeout',
          'random_page_cost', 'max_worker_processes', 'max_parallel_workers', 'autovacuum', 'statement_timeout', 'idle_in_transaction_session_timeout', 'log_min_duration_statement')
        order by 1"""), "성능에 영향을 주는 주요 설정입니다.", overrides=[override("이름", width=320), override("구분", width=110)])

    b.section("설정 방법", collapsed=True)
    help = b.text(24, 14, POSTGRES_HELP)
    return dashboard("postgresql-monitoring", "PostgreSQL 모니터링", "PostgreSQL 서버 1대의 현재 상태를 보여 줍니다. 별도 설치 없이 Grafana에 등록된 PostgreSQL 데이터 소스를 사용합니다.",
                     ["postgresql", "모니터링"], ds_variable("postgres", "PostgreSQL", "grafana-postgresql-datasource"), b.panels, help, time={"from": "now-1h", "to": "now"}, refresh="30s")


POSTGRES_HELP = """#### DB 선택
화면 위쪽 **PostgreSQL** 목록에서 선택합니다. 새 DB를 연결하려면 **Connections → Data sources**(연결 → 데이터 소스)에서 PostgreSQL을 추가하세요.

#### '권한 필요'로 표시되는 경우
Grafana가 사용하는 DB 계정에 다른 Session을 조회할 권한이 없는 것입니다. DB 관리자 계정으로 아래 명령을 한 번 실행하세요. 테이블 조회 권한은 아니지만, 실행 중인 쿼리의 전문(조건에 입력된 값 포함)이 보이게 됩니다.

```sql
GRANT pg_monitor TO 계정이름;
```

PostgreSQL 9.6에는 이 권한이 없어, superuser 계정으로 연결해야 볼 수 있습니다.

#### Slow Query를 보려면
`postgresql.conf`에 `shared_preload_libraries = 'pg_stat_statements'`를 추가하고 PostgreSQL을 재시작한 뒤, Grafana가 연결하는 DB에서 아래 명령을 한 번 실행합니다.

```sql
CREATE EXTENSION pg_stat_statements;
```"""

# Reads the counters twice, two seconds apart, inside one statement. Clearing the statistics snapshot in between makes the second read see new values.
TPS = """
    with a as (select clock_timestamp() as t, sum(pg_stat_get_db_xact_commit(oid) + pg_stat_get_db_xact_rollback(oid)) as n from pg_database),
      w as (select pg_sleep(2)::text || pg_stat_clear_snapshot()::text as x from a),
      b as (select clock_timestamp() as t, sum(pg_stat_get_db_xact_commit(d.oid) + pg_stat_get_db_xact_rollback(d.oid)) as n from w, pg_database d where w.x is not null)
    select greatest(b.n - a.n - 1, 0) / extract(epoch from b.t - a.t) as tps from a, b"""

# Built as text, because a query that names pg_stat_statements fails where the extension is missing.
SLOW = f"""
    with ext as (select quote_ident(n.nspname) || '.pg_stat_statements' as rel, case when current_setting('server_version_num')::int >= 130000 then 'exec_time' else 'time' end as t
        from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pg_stat_statements'),
      doc as (select query_to_xml('select json_agg(s) as j from (select left(regexp_replace(query, ''\\s+'', '' '', ''g''), 500) as q, calls, total_' || t || ' as total, mean_' || t || ' as mean, max_' || t
        || ' as max, rows as n from ' || rel || ' where query not like ''{MINE}'' order by total_' || t || ' desc limit 30) s', true, false, '') as x from ext)
    select r.q as "쿼리", r.calls as "Calls", r.total as "총 시간", r.mean as "평균 시간", r.max as "최대 시간", r.n as "Rows"
    from doc, json_to_recordset(replace(replace(replace((xpath('//j/text()', x))[1]::text, '&lt;', '<'), '&gt;', '>'), '&amp;', '&')::json)
      as r(q text, calls bigint, total float8, mean float8, max float8, n bigint)
    order by 3 desc"""

# ------------------------------------------------------------------------------------------------ Servers
# The readings of all servers lie in one table per day (KST), as KST wall-clock times.
READINGS = """(
  SELECT create_date, create_date AT TIME ZONE 'Asia/Seoul' AS ts, host_name, mkey, value  -- 저장값(KST 벽시계) → 실제 시각
  FROM $tbl
  UNION ALL
  SELECT create_date, create_date AT TIME ZONE 'Asia/Seoul', host_name, mkey, value
  FROM $tbl_yest
  WHERE '$tbl_yest' <> '$tbl'  -- 범위가 테이블 하나 안이면 이 테이블은 아예 안 읽음
) src"""
IN_RANGE = """create_date >= to_timestamp($__unixEpochFrom()) AT TIME ZONE 'Asia/Seoul'  -- 범위 시작
  AND create_date >= to_timestamp($__unixEpochTo() - 86400) AT TIME ZONE 'Asia/Seoul'  -- 24h 상한
  AND create_date <= to_timestamp($__unixEpochTo()) AT TIME ZONE 'Asia/Seoul'  -- 범위 끝"""
RANGE_END = "least(now(), to_timestamp($__unixEpochTo()))"
WARN = "${warn:sqlstring}::numeric"
STALE = 10  # minutes
# Reads like "Filesystem Usage (/proj)" for System#Filesystem Usage#Filesystem#/proj#.
METRIC_NAME = """concat(p[2],
    CASE WHEN strpos(lower(p[2]), lower(p[3])) = 0 THEN ' · ' || p[3] END,
    ' (' || nullif(array_to_string(p[4:array_length(p, 1) - 1], '#'), '') || ')',
    CASE WHEN p[1] <> 'System' THEN ' · ' || p[1] END)"""


def chosen(var):
    """The chosen values. Unlike IN (...), this stays valid SQL while nothing is chosen."""
    return f"ARRAY[${{{var}:sqlstring}}]::text[]"


def metrics(var="mkey"):
    return f"""metrics AS (  -- 고른 지표의 이름과 종류. mkey = '클래스#지표#리소스#인스턴스#'
  SELECT mkey, pos, name, is_percent, is_percent AND name !~* '(idle|free|avail|hit|success)' AS warns  -- 높을수록 좋은 지표는 경고하지 않음
  FROM (
    SELECT mkey, pos, {METRIC_NAME} AS name,
      p[2] ~* '(usage|busy|util|ratio|percent|%|사용률|점유율|^cpu (user|sys|wait|iowait|idle|nice|steal))' AS is_percent
    FROM unnest({chosen(var)}) WITH ORDINALITY AS k(mkey, pos), LATERAL string_to_array(mkey, '#') AS s(p)
  ) m
)"""


def latest(var="mkey"):
    return f"""latest AS (  -- 서버·지표마다 가장 최근 값 하나 (범위 끝에서 1시간 전까지)
  SELECT h.host_name, k.mkey, v.value, v.create_date
  FROM unnest({chosen("hosts")}) AS h(host_name) CROSS JOIN unnest({chosen(var)}) AS k(mkey) CROSS JOIN LATERAL (
    {newest("t.host_name = h.host_name AND t.mkey = k.mkey")}
  ) v
)"""


def newest(where):
    """One probe of the primary key (host_name, mkey, create_date) per table."""
    return f"""SELECT value, create_date FROM (
      SELECT host_name, mkey, create_date, value FROM $tbl
      UNION ALL
      SELECT host_name, mkey, create_date, value FROM $tbl_yest WHERE '$tbl_yest' <> '$tbl'
    ) t
    WHERE {where}
      AND create_date >= ({RANGE_END} - interval '1 hour') AT TIME ZONE 'Asia/Seoul' AND create_date <= {RANGE_END} AT TIME ZONE 'Asia/Seoul'
    ORDER BY create_date DESC LIMIT 1"""


def drawn(var="mkey"):
    return f"""{latest(var)}, drawn AS (  -- 이 지표의 값이 지금 높은 서버부터
  SELECT host_name, h.pos FROM unnest({chosen("hosts")}) WITH ORDINALITY AS h(host_name, pos) LEFT JOIN latest USING (host_name)
  ORDER BY value DESC NULLS LAST, host_name LIMIT ${{top:sqlstring}}::int
)"""


def readings(select, var="mkey", tail="GROUP BY 1, 2\nORDER BY 1, 2"):
    return f"""WITH {drawn(var)}
SELECT
{select}
FROM {READINGS}
WHERE mkey = ANY ({chosen(var)})
  AND host_name = ANY (ARRAY(SELECT host_name FROM drawn))
  AND {IN_RANGE}
{tail}"""


def pg(ref, q, form="table"):
    return {"refId": ref, "datasource": PDS, "format": form, "rawQuery": True, "editorMode": "code", "rawSql": q}


# Shades of Grafana's palette, ordered so that neighbours stay apart in both themes and for red-green blindness. Red is left for warnings.
LINE_COLORS = ["blue", "semi-dark-yellow", "dark-green", "super-light-blue", "dark-purple", "green", "semi-dark-orange", "light-blue", "light-green", "purple",
               "light-purple", "dark-blue", "super-light-purple", "dark-yellow"]


def look(select, var="mkey", source="kinds", decimals="NULL", top="NULL", servers=None, more=""):
    """Unit, scale and warning line. A percentage is told by the name of the metric, unless its values say otherwise."""
    return pg("look", f"""WITH {servers or latest(var)}, {metrics(var)}, kinds AS (
  SELECT m.mkey, m.pos, m.name, max(l.value) AS top, m.is_percent AND coalesce(max(l.value), 0) <= 100 AS is_percent, m.warns AND coalesce(max(l.value), 0) <= 100 AS warns
  FROM metrics m LEFT JOIN latest l USING (mkey) GROUP BY m.mkey, m.pos, m.name, m.is_percent, m.warns
){more}
SELECT {select},
  CASE WHEN is_percent THEN 'percent' END AS unit, CASE WHEN is_percent THEN {decimals} END AS decimals,
  CASE WHEN is_percent THEN 0 END AS min, CASE WHEN is_percent THEN 100 ELSE {top} END AS max, CASE WHEN warns THEN {WARN} END AS warn
FROM {source}""")


def look_by_server(var="mkey", decimals="NULL"):
    n = len(LINE_COLORS)
    colors = ", ".join(f"'{c}'" for c in LINE_COLORS)
    return look(f"host_name AS \"이름\", (ARRAY[{colors}])[coalesce(free.color, own) + 1] AS color", var,
                "own CROSS JOIN kinds LEFT JOIN free ON own.nth > 1 AND free.n = own.spare", decimals, servers=drawn(var), more=f""", own AS (  -- 서버마다 자기 색. 겹치면 뒤의 서버가 남는 색을 씀
  SELECT host_name, own, nth, sum((nth > 1)::int) OVER (ORDER BY pos) AS spare
  FROM (SELECT host_name, pos, (pos::int - 1) % {n} AS own, row_number() OVER (PARTITION BY (pos::int - 1) % {n} ORDER BY pos) AS nth FROM drawn) d
), free AS (
  SELECT color, row_number() OVER (ORDER BY color) AS n FROM generate_series(0, {n - 1}) AS color WHERE color NOT IN (SELECT own FROM own)
)""")


def use_look(by_name=True):
    how = {"applyTo": {"id": "dynamic_field_name", "options": "이름"}} if by_name else {}
    return {"id": "configFromData", "options": {"configRefId": "look", **how, "mappings": [
        {"fieldName": "warn", "handlerKey": "threshold1", "handlerArguments": {"threshold": {"color": "red"}}}, {"fieldName": "표시", "handlerKey": "displayName"},
        *([] if by_name else [{"fieldName": "color", "handlerKey": "__ignore"}])]}}


TREND = """  $__timeGroupAlias(ts, $__interval),
  host_name AS metric,
  ${calc:raw}(value) AS value"""

# Leaves out the first cell where the time range starts in the middle of it: only the last digit of its number would be visible.
FULL_BUCKETS = """GROUP BY 1, 2
HAVING $__timeGroup(ts, $__interval) >= GREATEST($__unixEpochFrom(), $__unixEpochTo() - 86400)
ORDER BY 1, 2"""

# Reads only the one server of each metric that the tile shows.
TOP_SERVER = f"""WITH {latest()}, {metrics()}, top AS (  -- 지표마다 지금 가장 높은 서버
  SELECT DISTINCT ON (mkey) mkey, host_name FROM latest ORDER BY mkey, value DESC, host_name
)
SELECT
  $__timeGroupAlias(ts, $__interval, previous),  -- 빈 칸은 앞의 값으로. 작은 그래프는 빈 칸이 있으면 선을 잇지 못함
  to_char(pos, 'FM000') AS metric,  -- 고른 순서대로 놓이게. 보이는 이름은 look 쿼리가 정함
  (array_agg(value ORDER BY create_date DESC))[1] AS value
FROM top JOIN metrics USING (mkey) CROSS JOIN LATERAL (
  SELECT create_date, create_date AT TIME ZONE 'Asia/Seoul' AS ts, value
  FROM (SELECT * FROM $tbl) t WHERE t.host_name = top.host_name AND t.mkey = top.mkey
  UNION ALL
  SELECT create_date, create_date AT TIME ZONE 'Asia/Seoul', value
  FROM (SELECT * FROM $tbl_yest) t WHERE t.host_name = top.host_name AND t.mkey = top.mkey AND '$tbl_yest' <> '$tbl'
) src
WHERE {IN_RANGE}
GROUP BY 1, 2
ORDER BY 1, 2"""

STATES = f"""{latest()}, {metrics()}, grid AS (  -- 값이 없는 서버와 지표도 한 줄씩
  SELECT h.host_name, m.pos, m.name, l.value, l.create_date, m.warns AND max(l.value) OVER (PARTITION BY m.pos) <= 100 AS warns
  FROM unnest({chosen("hosts")}) AS h(host_name) CROSS JOIN metrics m
  LEFT JOIN latest l ON l.host_name = h.host_name AND l.mkey = m.mkey
), seen AS (
  SELECT host_name, max(CASE WHEN warns THEN value END) AS worst,
    floor(extract(epoch FROM {RANGE_END} AT TIME ZONE 'Asia/Seoul' - max(create_date)) / 60)::numeric AS minutes
  FROM grid GROUP BY host_name
)"""
GRID = f"""WITH {STATES}
SELECT host_name AS "서버", name AS "지표", value AS "값", note AS "내용"
FROM (
  SELECT host_name, pos, name, value, CASE WHEN warns AND value >= {WARN} THEN name || ' ' || round(value::numeric, 1) || '%' END AS note
  FROM grid
  UNION ALL
  SELECT host_name, 0, '마지막 수집', minutes,
    CASE WHEN host_name LIKE '(%대가 더 있습니다)' THEN '서버 검색에 이름을 입력해 범위를 좁혀 주세요'
      WHEN minutes IS NULL THEN '1시간 넘게 값이 없음' WHEN minutes >= {STALE} THEN minutes || '분째 값이 없음' END
  FROM seen
) r JOIN seen USING (host_name)
ORDER BY worst DESC NULLS LAST, host_name, pos"""
SUMMARY = f"""WITH {STATES}
SELECT count(*) AS "서버", count(*) FILTER (WHERE worst >= {WARN}) AS "경고", count(*) FILTER (WHERE minutes IS NULL OR minutes >= {STALE}) AS "값 없음"
FROM seen WHERE host_name NOT LIKE '(%'"""

# Jumps from one name to the next in the primary key (host_name, mkey, create_date) instead of reading the readings.
NAMES = "(SELECT host_name, mkey FROM $tbl UNION ALL SELECT host_name, mkey FROM $tbl_yest) t"
# Any of the words may be part of the name, none of those that start with "-"; * stands for anything.
MOST = 300
HOSTS = f"""WITH RECURSIVE h AS (
  SELECT (SELECT min(host_name) FROM {NAMES})::text AS host_name
  UNION ALL
  SELECT (SELECT min(t.host_name) FROM {NAMES} WHERE t.host_name > h.host_name)::text FROM h WHERE h.host_name IS NOT NULL
), words AS (
  SELECT word LIKE '-%' AS leave_out, '%' || replace(replace(ltrim(word, '-'), '_', '\\_'), '*', '%') || '%' AS pattern
  FROM regexp_split_to_table(${{search:sqlstring}}, '[ ,|]+') AS word WHERE ltrim(word, '-') <> ''
), found AS (
  SELECT host_name, row_number() OVER (ORDER BY host_name) AS n, count(*) OVER () AS total FROM h
  WHERE host_name IS NOT NULL
    AND (NOT EXISTS (SELECT 1 FROM words WHERE NOT leave_out) OR host_name ILIKE ANY (ARRAY(SELECT pattern FROM words WHERE NOT leave_out)))
    AND NOT host_name ILIKE ANY (ARRAY(SELECT pattern FROM words WHERE leave_out))
)
SELECT host_name FROM found WHERE n <= {MOST}
UNION ALL
SELECT '(' || total - {MOST} || '대가 더 있습니다)' FROM found WHERE n = {MOST} + 1
UNION ALL
SELECT CASE WHEN '$tbl' LIKE '(%' THEN '(이 기간의 history_날짜 테이블이 없습니다)' ELSE '(검색된 서버가 없습니다)' END
WHERE NOT EXISTS (SELECT 1 FROM found)"""
DEFAULT_MKEYS = ["System#CPU Usage#CPU##", "System#Memory Usage#Memory##", "System#Filesystem Usage#Filesystem#/proj#", "System#Disk I/O Busy#Disk##", "System#Process Count#Process##"]
DEFAULT_NAMES = ["CPU Usage", "Memory Usage", "Filesystem Usage (/proj)", "Disk I/O Busy", "Process Count"]
NAMES_OF_SERVERS = f"""k AS (  -- 고른 서버들이 가진 mkey 목록
  SELECT host_name, ''::text AS mkey FROM unnest({chosen("hosts")}) AS h(host_name)
  UNION ALL
  SELECT k.host_name, (SELECT min(t.mkey) FROM {NAMES} WHERE t.host_name = k.host_name AND t.mkey > k.mkey)::text FROM k WHERE k.mkey IS NOT NULL
)"""
MKEYS = f"""WITH RECURSIVE {NAMES_OF_SERVERS}, found AS (
  SELECT mkey FROM k WHERE mkey <> ''
  UNION SELECT unnest(ARRAY[{", ".join(f"'{m}'" for m in DEFAULT_MKEYS)}])
)
SELECT mkey AS __value, {METRIC_NAME} AS __text
FROM found, LATERAL string_to_array(mkey, '#') AS s(p)
ORDER BY p[1] <> 'System', 2"""
FILE_SYSTEMS = f"""WITH RECURSIVE k AS (  -- 파일시스템 지표의 mkey만 차례로 건너뛰며 찾음
  SELECT host_name, 'System#Filesystem Usage'::text AS mkey FROM unnest({chosen("hosts")}) AS h(host_name)
  UNION ALL
  SELECT k.host_name, (SELECT min(t.mkey) FROM {NAMES} WHERE t.host_name = k.host_name AND t.mkey > k.mkey)::text FROM k WHERE k.mkey LIKE 'System#Filesystem Usage%'
)
SELECT k.host_name AS "서버", split_part(k.mkey, '#', 4) AS "Filesystem", v.value AS "사용률"
FROM k CROSS JOIN LATERAL (
    {newest("t.host_name = k.host_name AND t.mkey = k.mkey")}
) v
WHERE k.mkey LIKE 'System#Filesystem Usage#%'
ORDER BY 3 DESC, 1, 2 LIMIT 100"""
NO_TABLE = "(SELECT NULL::timestamp AS create_date, NULL::text AS host_name, NULL::text AS mkey, NULL::numeric AS value WHERE false) AS none"


def day_table(first, second):
    """The table of one end of the time range. Shortly after midnight, or for a day without a table, the other end stands in."""
    return f"""SELECT coalesce(to_regclass({first})::text, to_regclass({second})::text, '{NO_TABLE}')
FROM (SELECT
  'history_' || to_char(to_timestamp($__unixEpochTo()) AT TIME ZONE 'Asia/Seoul', 'YYYYMMDD') AS last_day,
  'history_' || to_char(to_timestamp(GREATEST($__unixEpochFrom(), $__unixEpochTo() - 86400)) AT TIME ZONE 'Asia/Seoul', 'YYYYMMDD') AS first_day) d"""


def variable(kind, name, label, query, desc="", **more):
    v = {"name": name, "label": label, "type": kind, "query": query, "description": desc, "hide": 0, "options": [], "current": {}, **more}
    if kind == "query":
        v = {"datasource": PDS, "definition": query, "refresh": 1, "regex": "", "sort": 0, "allowCustomValue": False, **v}
    return v


MAP = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "server-map.js"), encoding="utf-8").read().strip()


def servers():
    b = Board(PDS)
    here = "/d/server-monitoring?" + "&".join("${%s:queryparam}" % v for v in ("postgres", "search", "mkey", "focus", "top", "calc", "warn")) + "&${__url_time_range}"
    b.stat("요약", 4, 5, [pg("A", SUMMARY)], "선택한 서버 수, 경고 기준을 넘은 서버 수, 10분 이상 값이 수집되지 않은 서버 수입니다.", field="/.*/", unit="none")
    b.panels[-1]["options"].update({"textMode": "value_and_name", "orientation": "horizontal", "justifyMode": "auto", "text": {"titleSize": 14, "valueSize": 26}})
    b.panels[-1]["fieldConfig"]["overrides"] = [
        override("경고", thresholds=steps(("text", None), ("red", 1))), override("값 없음", thresholds=steps(("text", None), ("orange", 1)))]
    b.add("stat", "지표별 최고 서버", 20, 5, [pg("A", TOP_SERVER, "time_series"), look("""to_char(pos, 'FM000') AS "이름",
  name || coalesce(' · ' || (SELECT (array_agg(host_name ORDER BY value DESC, host_name))[1] || coalesce(' 외 ' || nullif(greatest(count(*) FILTER (WHERE warns AND value >= """ + WARN + """) - 1, 0), 0) || '대', '')
    FROM latest l WHERE l.mkey = kinds.mkey), '') AS "표시\"""", decimals=1)],
          "선택한 서버 중 값이 가장 높은 서버와 그 추이입니다. 경고 기준을 넘으면 빨간색으로 바뀌고, 기준을 넘은 서버가 더 있으면 '외 2대'와 같이 표시됩니다.", interval="1m", maxDataPoints=120, transformations=[use_look()],
          fieldConfig={"defaults": {"color": {"mode": "thresholds"}, "unit": "short", "thresholds": steps((BLUE, None)), "noValue": "-"}, "overrides": []},
          options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False}, "colorMode": "value", "graphMode": "area", "justifyMode": "auto",
                   "textMode": "value_and_name", "orientation": "vertical", "wideLayout": False, "showPercentChange": False, "text": {"titleSize": 12, "valueSize": 30}})
    map_ = b.add("volkovlabs-echarts-panel", "서버 맵", 24, 8, None, "한 칸이 서버 1대이며 이름순으로 표시됩니다. 숫자와 색은 해당 서버의 퍼센트 지표 중 가장 높은 값입니다. 값이 높을수록 진해지고, 경고 기준을 넘으면 빨간색으로 바뀝니다. "
                 "주황색 테두리는 값이 수집되지 않는 서버입니다. 마우스를 올리면 전체 지표가 표시되고, 클릭하면 해당 서버만 볼 수 있습니다. 다시 클릭하면 원래대로 돌아갑니다.",
                 options={"renderer": "canvas", "map": "none", "editorMode": "code", "editor": {"format": "none"}, "themeEditor": {"name": "default", "config": "{}"}, "getOption": MAP})
    grid = b.table("서버별 현재 값", 17, 16, [pg("A", GRID), look("name AS \"이름\"", decimals=1, top="greatest(top, 1)")], "사용률이 높은 서버부터 표시합니다. 서버 이름을 클릭하면 해당 서버만 볼 수 있습니다. '마지막 수집'은 선택한 기간의 끝(보통 현재)을 기준으로 합니다.",
                   empty="데이터가 없습니다. 위쪽의 PostgreSQL과 서버 검색을 확인하세요.", overrides=[
                       override("서버", width=130, cell={"type": "auto"}, links=[{"title": "이 서버만 보기", "url": here + "&var-hosts=${__value.text}"}]),
                       override("마지막 수집", width=88, align="right", unit="suffix:분 전", decimals=0, cell=TEXT_CELL, noValue="없음", thresholds=steps(("text", None), ("orange", STALE)),
                                mappings=values({"0": ("방금", None)}))],
                   transformations=[{"id": "groupingToMatrix", "filter": {"id": "byRefId", "options": "A"}, "options": {"columnField": "지표", "rowField": "서버", "valueField": "값", "emptyValue": "null"}},
                                    use_look(), {"id": "organize", "options": {"renameByName": {"서버\\지표": "서버"}}}])
    b.panels[-1]["fieldConfig"]["defaults"].update({"color": {"mode": "thresholds"}, "thresholds": steps((BLUE, None)), "min": 0, "unit": "short"})
    b.panels[-1]["fieldConfig"]["defaults"]["custom"].update({"cellOptions": BAR_CELL, "wrapHeaderText": True, "minWidth": 95})
    b.panels[-1]["options"]["frozenColumns"] = {"left": 2}
    b.source(map_, shared(grid))
    b.table("확인 필요", 7, 8, shared(grid), "경고 기준을 넘은 지표와 값이 수집되지 않는 서버입니다.", empty="해당하는 서버가 없습니다", overrides=[
        override("서버", width=100, **{"custom.wrapText": True}), override("내용", cell=TEXT_CELL, color=fixed("red"), least=120, **{"custom.wrapText": True})],
            transformations=[{"id": "filterByRefId", "options": {"include": "A"}},
                             {"id": "filterByValue", "options": {"type": "include", "match": "any", "filters": [{"fieldName": "내용", "config": {"id": "isNotNull", "options": {}}}]}},
                             only("서버", "내용")])
    b.table("Filesystem 사용률 상위", 7, 8, [pg("A", FILE_SYSTEMS), pg("look", f"SELECT {WARN} AS warn")], "선택한 서버의 모든 Filesystem을 사용률이 높은 순서로 표시합니다. '지표'에서 선택하지 않은 Filesystem도 포함됩니다.", empty="Filesystem 지표가 없습니다", overrides=[
        override("서버", least=75), override("Filesystem", least=65), override("사용률", least=108, cell=BAR_CELL, unit="percent", decimals=1, min=0, max=100, color={"mode": "thresholds"})], transformations=[use_look(False)])
    b.panels[-1]["fieldConfig"]["defaults"]["thresholds"] = steps((BLUE, None))
    b.panels[-1]["gridPos"].update(x=17, y=b.panels[-2]["gridPos"]["y"] + 8)
    b.y, b.x, b.h = b.panels[-3]["gridPos"]["y"], 0, 16

    b.section("추이 · $top")
    b.add("timeseries", "$mkey", 24, 9, [pg("A", readings(TREND), "time_series"), look_by_server()], "선 하나가 서버 1대입니다. 서버가 많으면 현재 값이 높은 서버만 표시하며, 위쪽의 '그래프 표시'에서 몇 대까지 표시할지 선택할 수 있습니다. "
          "오른쪽 범례에서 서버 이름을 클릭하면 해당 서버만 볼 수 있습니다. 최대 24시간까지 조회합니다.",
          repeat="mkey", repeatDirection="h", maxPerRow=2, interval="1m", maxDataPoints=400, transformations=[use_look()],
          fieldConfig={"defaults": {"color": {"mode": "palette-classic"}, "unit": "short", "noValue": "데이터가 없습니다", "thresholds": steps(("transparent", None)), "custom": {
              "drawStyle": "line", "lineInterpolation": "linear", "lineWidth": 1, "fillOpacity": 0, "showPoints": "auto", "pointSize": 5, "spanNulls": 420000, "insertNulls": 420000,
              "axisBorderShow": False, "thresholdsStyle": {"mode": "dashed"}}}, "overrides": []},
          options={"legend": {"showLegend": True, "displayMode": "table", "placement": "right", "calcs": ["lastNotNull", "max"], "sortBy": "Last *", "sortDesc": True, "width": 230},
                   "tooltip": {"mode": "multi", "sort": "desc", "hideZeros": False}})

    b.section("지표 상세 · $top (위쪽의 '상세 지표'에서 선택)")
    b.add("status-history", "$focus: 서버 × 시간", 15, 12, [pg("A", readings(TREND, "focus", FULL_BUCKETS), "time_series"), look_by_server("focus", decimals=0)],
          "한 줄이 서버 1대이며, 색이 진할수록 값이 높습니다. 어느 서버의 부하가 언제 높았는지 한눈에 볼 수 있습니다.",
          interval="1m", maxDataPoints=24, transformations=[use_look(False)],
          fieldConfig={"defaults": {"color": {"mode": "continuous-blues"}, "unit": "short", "min": 0, "noValue": "-", "custom": {"fillOpacity": 100, "lineWidth": 0}}, "overrides": []},
          options={"showValue": "auto", "rowHeight": 0.92, "colWidth": 0.96, "perPage": 20, "legend": {"showLegend": False, "displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "single", "sort": "none"}})
    b.table("$focus: 기간 통계", 9, 12, [pg("A", readings("""  host_name AS "서버",
  avg(value) AS "평균",
  max(value) AS "최고",
  (array_agg(ts ORDER BY value DESC, ts DESC))[1] AS "최고 시각",
  min(value) AS "최저\"""", "focus", tail="GROUP BY 1\nORDER BY 3 DESC")), look_by_server("focus", decimals=1)], "선택한 시간 범위의 통계입니다(최대 24시간). 모든 서버의 통계를 보려면 '그래프 표시'를 '전체 서버'로 바꾸세요.", overrides=[
        override("서버", least=80), override("평균", width=62), override("최고", width=62, cell=TEXT_CELL, color={"mode": "thresholds"}), override("최저", width=62), override("최고 시각", width=100, unit="time:MM-DD HH:mm")], transformations=[use_look(False)])
    b.panels[-1]["fieldConfig"]["defaults"]["unit"] = "short"

    b.section("설정 방법", collapsed=True)
    help = b.text(24, 21, SERVER_HELP)
    more = {"multi": False, "includeAll": False}
    d = dashboard("server-monitoring", "서버 모니터링", "일별 테이블(history_날짜)에 저장된 서버 지표를 보여 줍니다. 서버와 지표(mkey)는 위쪽에서 선택합니다.", ["서버", "모니터링"],
                  ds_variable("postgres", "PostgreSQL", "grafana-postgresql-datasource"), b.panels, help, time={"from": "now-24h", "to": "now"}, refresh="1m", weekStart="monday",
                  timepicker={"quick_ranges": [{"display": t, "from": f, "to": u} for t, f, u in (
                      ("최근 15분", "now-15m", "now"), ("최근 1시간", "now-1h", "now"), ("최근 3시간", "now-3h", "now"), ("최근 6시간", "now-6h", "now"), ("최근 12시간", "now-12h", "now"),
                      ("최근 24시간", "now-24h", "now"), ("오늘", "now/d", "now"), ("어제", "now-1d/d", "now-1d/d"), ("그저께", "now-2d/d", "now-2d/d"))]})
    d["templating"]["list"] += [
        # The time range decides which tables are read, so both follow it at every refresh and stay out of the address.
        variable("query", "tbl_yest", "", day_table("first_day", "last_day"), hide=2, refresh=2, skipUrlSync=True, **more),
        variable("query", "tbl", "", day_table("last_day", "first_day"), hide=2, refresh=2, skipUrlSync=True, **more),
        variable("textbox", "search", "서버 검색", "", f"서버 이름의 일부를 입력하세요. 여러 개는 쉼표로 구분하고, 제외할 이름은 앞에 -를 붙입니다. 예: web, was, -dev. 비워 두면 전체 서버를 표시합니다(최대 {MOST}대).", current={"text": "", "value": ""}),
        variable("query", "hosts", "서버", HOSTS, multi=True, includeAll=True, current={"text": ["All"], "value": ["$__all"]}),
        variable("query", "mkey", "지표", MKEYS, "선택한 지표마다 타일, 표, 그래프가 추가됩니다. 목록에는 선택한 서버에서 수집되는 mkey가 표시됩니다.", multi=True, includeAll=False, current={"text": DEFAULT_NAMES, "value": DEFAULT_MKEYS}),
        variable("query", "focus", "상세 지표", f"SELECT mkey AS __value, name AS __text FROM (WITH {metrics()} SELECT * FROM metrics) m ORDER BY pos", "맨 아래 '지표 상세'에 표시할 지표입니다.", **more),
        variable("custom", "top", "그래프 표시", "상위 10대 : 10, 상위 20대 : 20, 상위 50대 : 50, 전체 서버 : 1000", "그래프마다 현재 값이 높은 서버를 몇 대까지 표시할지 선택합니다. 많이 표시할수록 DB 조회량이 늘어납니다. 요약, 서버 맵, 표에는 항상 전체 서버가 표시됩니다.",
                 current={"text": "상위 10대", "value": "10"}, **more),
        variable("custom", "calc", "집계", "평균 : avg, 최고 : max, 최저 : min", "그래프의 한 지점에 여러 값이 있을 때 집계하는 방식입니다. 순간적인 Peak를 찾으려면 '최고'로 바꾸세요.", current={"text": "평균", "value": "avg"}, **more),
        variable("custom", "warn", "경고 기준", "70% : 70, 80% : 80, 90% : 90, 95% : 95", "퍼센트 지표가 이 값을 넘으면 빨간색으로 표시합니다.", current={"text": "80%", "value": "80"}, **more)]
    return d


SERVER_HELP = f"""#### 서버 선택
위쪽 **서버 검색**에 이름의 일부를 입력하면 해당 서버만 표시됩니다. 비워 두면 전체 서버를 표시합니다(최대 {MOST}대).
- `web, was` : web 또는 was가 포함된 서버
- `was*01` : `*`는 임의의 문자열
- `was, -dev` : was가 포함된 서버 중 dev가 포함된 서버 제외

일부 서버만 보려면 **서버**에서 선택하거나, 서버 맵 또는 표에서 서버를 클릭하세요.

#### 서버 타입별로 대시보드 나누기
서버 타입별로 대시보드를 따로 저장해 두면 편리합니다.
1. **서버 검색**에 해당 타입의 이름을 입력합니다.
2. 오른쪽 위 **Edit**(편집)을 누르고, **Save**(저장) 옆 화살표에서 **Save as copy**(사본으로 저장)를 선택합니다.
3. 이름을 바꿔 저장합니다. 현재 선택한 서버, 지표, 경고 기준이 사본의 기본값이 됩니다.

기존 대시보드의 기본값을 바꾸려면 저장 화면에서 **Update default variable values**(기본 변수 값 업데이트)를 켜세요.

#### 지표(mkey) 변경
**지표**에서 선택한 항목에 따라 타일, 표, 그래프가 자동으로 추가되거나 제거됩니다. 목록에는 선택한 서버에서 실제로 수집되는 mkey가 표시되고, 이름은 mkey에서 가져옵니다. 예를 들어 `System#Filesystem Usage#Filesystem#/proj#`는 Filesystem Usage (/proj)로 표시됩니다.

이름에 Usage, Busy, Util, Ratio, %가 포함되고 값이 100 이하이면 퍼센트로 간주해 0~100% 축과 경고선을 표시합니다. 그 외 지표는 숫자 그대로 표시합니다.

#### 그래프에 표시할 서버 수
선이 많으면 알아보기 어려우므로, 그래프마다 현재 값이 높은 상위 10대만 표시합니다. **그래프 표시**에서 상위 20대, 상위 50대, 전체 서버로 바꿀 수 있으며, 많이 표시할수록 DB 조회량이 늘어납니다. 요약, 서버 맵, 표에는 항상 선택한 서버가 모두 표시됩니다.

#### 참고
- 한 번에 최대 24시간까지 조회합니다. 이전 데이터는 시간 범위를 해당 날짜로 옮기면 볼 수 있습니다.
- 일별 테이블 이름이 `history_20261223` 형식이 아니면, 대시보드 설정의 변수 `tbl`과 `tbl_yest`에서 `history_`를 수정하세요."""

# ------------------------------------------------------------------------------------------------ JSON
# Documents to look at before a table is chosen: requests of three services over the chosen time range.
SAMPLE = """SELECT n::text AS id, ts, jsonb_build_object('service', service, 'level', level, 'message', message, 'duration_ms', ms,
  'user', jsonb_build_object('id', 'u' || (1000 + n % 17), 'dept', (ARRAY['영업', '운영', '개발'])[1 + n % 3]),
  'request', jsonb_build_object('method', (ARRAY['GET', 'POST'])[1 + n % 2], 'path', '/' || split_part(service, '-', 1) || 's', 'status', CASE level WHEN 'ERROR' THEN 500 ELSE 200 END),
  'tags', jsonb_build_array('web', (ARRAY['kr', 'us'])[1 + (n / 3) % 2])) AS doc
FROM (SELECT n, to_timestamp(@to - (n - 1) * (@to - @from) / 300.0) AS ts, (ARRAY['order-api', 'payment-api', 'user-api'])[1 + (n * 7) % 3] AS service,
    CASE WHEN n % 29 = 0 THEN 'ERROR' WHEN n % 11 = 0 THEN 'WARN' ELSE 'INFO' END AS level,
    CASE WHEN n % 29 = 0 THEN '응답 시간 초과' WHEN n % 11 = 0 THEN '재시도 후 성공' ELSE '처리 완료' END AS message,
    round((80 + 60 * sin(n / 15.0) + (n * 37) % 50 + CASE WHEN n % 29 = 0 THEN 900 ELSE 0 END)::numeric) AS ms
  FROM generate_series(1, 300) AS n) g"""
EXAMPLE = "예제 데이터"
NO_TIME = "사용 안 함"
JSON_TABLES = f"""SELECT '{EXAMPLE}' AS name, 0 AS n
UNION ALL
SELECT concat(n.nspname, '.', c.relname, '.', a.attname), 1
FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE a.atttypid IN ('json'::regtype, 'jsonb'::regtype) AND a.attnum > 0 AND NOT a.attisdropped AND c.relkind IN ('r', 'p', 'm')
  AND n.nspname NOT IN ('pg_catalog', 'information_schema') AND has_table_privilege(c.oid, 'select')"""
CHOSEN_TABLE = """pg_attribute j JOIN pg_class c ON c.oid = j.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace"""
IS_CHOSEN = "concat(n.nspname, '.', c.relname, '.', j.attname) = ${source:sqlstring} AND NOT j.attisdropped"
# A time column that starts an index comes first: reading the newest rows by any other one means reading the whole table.
TIME_COLUMNS = f"""SELECT name FROM (
  SELECT 'ts' AS name, 0 AS n WHERE ${{source:sqlstring}} = '{EXAMPLE}'
  UNION ALL
  SELECT '{NO_TIME}', 1
  UNION ALL
  SELECT t.attname, CASE WHEN EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.oid AND i.indkey[0] = t.attnum) THEN 0 ELSE 2 END
  FROM {CHOSEN_TABLE} JOIN pg_attribute t ON t.attrelid = c.oid AND t.attnum > 0 AND NOT t.attisdropped AND t.atttypid IN ('timestamp'::regtype, 'timestamptz'::regtype)
  WHERE {IS_CHOSEN}
) o ORDER BY n, name"""


def json_source():
    """The SQL that reads the chosen column, written by the database, which knows how to quote the names. The dollar is added apart: the
    data source would fill in the time range here, instead of in the panels. The limits get the type of the column, so that its index serves."""
    sample = SAMPLE.replace("'", "''").replace("@from", "' || '$' || '__unixEpochFrom()").replace("@to", "' || '$' || '__unixEpochTo()")
    sample = sample.replace("__unixEpochFrom()", "__unixEpochFrom()' || '").replace("__unixEpochTo()", "__unixEpochTo()' || '")
    when = "to_timestamp(' || '$' || '__unixEpoch{}())::%2$s"
    return f"""SELECT '{sample}' WHERE ${{source:sqlstring}} = '{EXAMPLE}'
UNION ALL
SELECT CASE WHEN t.attname IS NULL
  THEN format('SELECT concat(t.tableoid, t.ctid) AS id, NULL::timestamptz AS ts, t.%1$I::jsonb AS doc FROM %2$I.%3$I t WHERE t.%1$I IS NOT NULL', j.attname, n.nspname, c.relname)
  ELSE format('SELECT concat(t.tableoid, t.ctid) AS id, t.%1$I::timestamptz AS ts, t.%3$I::jsonb AS doc FROM %4$I.%5$I t WHERE t.%3$I IS NOT NULL AND t.%1$I BETWEEN {when.format("From")} AND {when.format("To")} ORDER BY t.%1$I DESC',
    t.attname, format_type(t.atttypid, NULL), j.attname, n.nspname, c.relname) END
FROM {CHOSEN_TABLE} LEFT JOIN pg_attribute t ON t.attrelid = c.oid AND t.attname = ${{time:sqlstring}} AND NOT t.attisdropped
WHERE {IS_CHOSEN}"""


DOCS = """docs AS (  -- 조회할 문서. id는 행의 위치, doc이 JSON
  SELECT id, ts, doc FROM (${data:raw}) t
  WHERE ${find:sqlstring} = '' OR doc::text ILIKE '%' || ${find:sqlstring} || '%'
  LIMIT ${limit:raw}
)"""
# Arrays stay in one piece here: their elements would each count as a key of their own.
PAIRS = f"""WITH RECURSIVE {DOCS}, tree AS (  -- 안쪽 Key까지 펼치기: request.path
  SELECT d.id, d.ts, e.key, e.value FROM docs d, jsonb_each(CASE jsonb_typeof(d.doc) WHEN 'object' THEN d.doc ELSE jsonb_build_object('(값)', d.doc) END) e
  UNION ALL
  SELECT t.id, t.ts, t.key || '.' || e.key, e.value FROM tree t, jsonb_each(CASE jsonb_typeof(t.value) WHEN 'object' THEN t.value ELSE '{{}}' END) e
), pairs AS (
  SELECT id, ts, key, value #>> '{{}}' AS value, jsonb_typeof(value) AS type FROM tree WHERE jsonb_typeof(value) <> 'object' OR value = '{{}}'
)"""
ONE_DOC = f"""WITH RECURSIVE {DOCS}, chosen AS (  -- 목록에서 클릭한 문서, 없으면 첫 번째 문서
  SELECT doc FROM docs ORDER BY id = ${{doc:sqlstring}} DESC, ts DESC NULLS LAST LIMIT 1
), tree AS (
  SELECT ''::text AS key, doc AS value, ARRAY[]::int[] AS place FROM chosen
  UNION ALL
  SELECT t.key || e.key, e.value, t.place || e.n::int
  FROM tree t, LATERAL (
    SELECT CASE WHEN t.key = '' THEN '' ELSE '.' END || o.key AS key, o.value, o.n FROM jsonb_each(CASE jsonb_typeof(t.value) WHEN 'object' THEN t.value ELSE '{{}}' END) WITH ORDINALITY AS o(key, value, n)
    UNION ALL
    SELECT '[' || a.n - 1 || ']', a.value, a.n FROM jsonb_array_elements(CASE jsonb_typeof(t.value) WHEN 'array' THEN t.value ELSE '[]' END) WITH ORDINALITY AS a(value, n)
  ) e
)
SELECT key AS "Key", coalesce(value #>> '{{}}', 'null') AS "Value", jsonb_typeof(value) AS "Type"
FROM tree WHERE jsonb_typeof(value) NOT IN ('object', 'array') OR value IN ('{{}}', '[]') ORDER BY place"""


def documents():
    b = Board(PDS)
    ask = lambda q, form="table": [pg("A", q, form)]
    here = "/d/json-viewer?" + "&".join("${%s:queryparam}" % v for v in ("postgres", "source", "time", "find", "limit", "key", "number")) + "&${__url_time_range}"
    total = f"""{PAIRS}
SELECT (SELECT count(*) FROM docs) AS docs, (SELECT count(DISTINCT key) FROM pairs) AS keys,
  (SELECT (extract(epoch FROM max(ts)) * 1000)::bigint FROM docs) AS newest, (SELECT avg(octet_length(doc::text)) FROM docs) AS size"""
    first = b.stat("조회 건수", 6, 3, ask(total), field="/^docs$/", unit="short", desc="조건에 맞는 문서(행) 수입니다. '최대 건수'까지만 조회하며, 이 화면의 모든 패널은 이 문서들을 대상으로 합니다.")
    b.stat("Key 수", 6, 3, shared(first), field="/^keys$/", unit="short", desc="문서에 있는 Key의 종류입니다. 안쪽 Key는 request.path처럼 점으로 이어 표시합니다.")
    b.stat("최근 데이터", 6, 3, shared(first), field="/^newest$/", unit="dateTimeFromNow", mappings=NOTHING, desc="조회한 문서 중 가장 최근 시각입니다.")
    b.stat("평균 크기", 6, 3, shared(first), field="/^size$/", unit="bytes", desc="문서 1건의 평균 크기입니다.")

    b.section("문서 1건을 Key - Value로 보기")
    docs = b.table("문서 목록", 13, 13, ask(f"""WITH {DOCS}
SELECT id, ts AS "시각", doc AS "JSON" FROM docs"""), "조회한 문서 목록입니다. 행을 클릭하면 오른쪽에 해당 문서의 Key - Value가 표시됩니다.", empty="데이터가 없습니다. 위쪽의 JSON 데이터와 시간 범위를 확인하세요.", overrides=[
        override("시각", width=160, unit="dateTimeAsIso"), override("JSON", least=200),
        {"matcher": {"id": "byRegexp", "options": "시각|JSON"}, "properties": [{"id": "links", "value": [{"title": "Key - Value로 보기", "url": here + "&var-doc=${__data.fields.id}"}]}]},
        override("id", **{"custom.hideFrom": {"viz": True}, "custom.hidden": True})])
    b.table("Key - Value", 11, 13, ask(ONE_DOC), "왼쪽 목록에서 클릭한 문서입니다. 선택하지 않으면 가장 최근 문서를 표시합니다.", empty="데이터가 없습니다", overrides=[
        override("Key", width=170), override("Value", least=140, **{"custom.wrapText": True, "custom.inspect": True}), override("Type", width=75)])

    b.section("Key를 컬럼으로 펼쳐 보기")
    b.table("Key별 컬럼", 24, 9, shared(docs), "최상위 Key를 컬럼으로 펼친 표입니다. 패널 편집 화면의 Transformations → Extract fields(필드 추출)로 만들었으며, 표시할 Key는 자동으로 정해집니다.", empty="데이터가 없습니다",
            overrides=[override("시각", width=160, unit="dateTimeAsIso")],
            transformations=[{"id": "extractFields", "options": {"source": "JSON", "format": "json", "replace": False, "keepTime": False}},
                             {"id": "organize", "options": {"excludeByName": {"id": True, "JSON": True}, "indexByName": {}, "renameByName": {}}}])

    b.section("Key 분석")
    b.table("Key 목록", 12, 11, ask(f"""{PAIRS}
SELECT key AS "Key", string_agg(DISTINCT type, ', ') AS "Type", 100.0 * count(DISTINCT id) / nullif((SELECT count(*) FROM docs), 0) AS "포함 비율", count(DISTINCT value) AS "값 종류", min(left(value, 80)) AS "예시"
FROM pairs GROUP BY 1 ORDER BY 3 DESC, 1"""), "조회한 문서에 있는 모든 Key입니다. 포함 비율은 해당 Key가 있는 문서의 비율입니다.", empty="데이터가 없습니다", overrides=[
        override("Key", least=130), override("Type", width=75), override("포함 비율", unit="percent", decimals=0, width=80), override("값 종류", unit="short", width=70), override("예시", least=110)])
    b.bars("$key 값 분포", 12, 11, ask(f"""{PAIRS}
SELECT left(coalesce(value, 'null'), 40) AS name, count(*) AS value FROM pairs WHERE key = ${{key:sqlstring}} GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 15"""), "위쪽의 '분석할 Key'에서 선택한 Key의 값별 건수입니다. 상위 15개만 표시합니다.", empty="데이터가 없습니다")
    b.add("timeseries", "$key별 건수 추이", 12, 9, ask(f"""{PAIRS}, top AS (
  SELECT value FROM pairs WHERE key = ${{key:sqlstring}} GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 5
)
SELECT $__timeGroupAlias(ts, $__interval, 0), CASE WHEN value IN (SELECT value FROM top) THEN left(value, 40) ELSE '기타' END AS metric, count(*) AS value
FROM pairs WHERE key = ${{key:sqlstring}} AND ts IS NOT NULL GROUP BY 1, 2 ORDER BY 1, 2""", "time_series"), "'분석할 Key'의 값별 건수 추이입니다. 상위 5개 외에는 '기타'로 묶습니다. 시간 컬럼을 선택해야 표시됩니다.",
          interval="1m", maxDataPoints=60, fieldConfig={"defaults": {"color": {"mode": "palette-classic"}, "unit": "short", "min": 0, "decimals": 0, "noValue": "시간 컬럼을 선택하세요", "custom": {
              "drawStyle": "bars", "fillOpacity": 70, "lineWidth": 0, "stacking": {"mode": "normal", "group": "A"}, "axisBorderShow": False}}, "overrides": [
                  override(n, color=fixed(c)) for n, c in (("INFO", BLUE), ("WARN", "orange"), ("ERROR", "red"))]},
          options={"legend": {"showLegend": True, "displayMode": "list", "placement": "bottom", "calcs": []}, "tooltip": {"mode": "multi", "sort": "desc"}})
    b.add("timeseries", "$number 추이", 12, 9, ask(f"""{PAIRS}
SELECT $__timeGroupAlias(ts, $__interval), avg(value::numeric) AS "평균", max(value::numeric) AS "최고"
FROM pairs WHERE key = ${{number:sqlstring}} AND type = 'number' AND ts IS NOT NULL GROUP BY 1 ORDER BY 1"""), "위쪽의 '숫자 Key'에서 선택한 Key의 추이입니다. 시간 컬럼을 선택해야 표시됩니다.",
          interval="1m", maxDataPoints=60, fieldConfig={"defaults": {"unit": "short", "noValue": "시간 컬럼과 숫자 Key를 선택하세요", "custom": {
              "drawStyle": "line", "lineWidth": 2, "fillOpacity": 0, "showPoints": "auto", "axisBorderShow": False, "spanNulls": True}}, "overrides": [override("평균", color=fixed(BLUE)), override("최고", color=fixed(ORANGE))]},
          options={"legend": {"showLegend": True, "displayMode": "list", "placement": "bottom", "calcs": []}, "tooltip": {"mode": "multi", "sort": "none"}})
    b.panels[-1]["targets"][0]["format"] = "time_series"

    b.section("설정 방법", collapsed=True)
    help = b.text(24, 21, JSON_HELP)
    d = dashboard("json-viewer", "JSON 데이터 조회", "PostgreSQL의 JSONB(JSON) 컬럼을 Key - Value, 컬럼, 그래프로 보여 주는 예시입니다. 처음에는 예제 데이터가 표시됩니다.", ["postgresql", "json"],
                  ds_variable("postgres", "PostgreSQL", "grafana-postgresql-datasource"), b.panels, help, time={"from": "now-24h", "to": "now"}, refresh="")
    one = {"multi": False, "includeAll": False}
    names = lambda where, order: f"{PAIRS}\nSELECT key FROM pairs {where}GROUP BY 1 ORDER BY {order}, 1"
    d["templating"]["list"] += [
        variable("query", "source", "JSON 데이터", f"SELECT name FROM ({JSON_TABLES}) t ORDER BY n, name", "JSONB 또는 JSON 컬럼이 있는 테이블 목록입니다. '스키마.테이블.컬럼'으로 표시됩니다.", current={"text": EXAMPLE, "value": EXAMPLE}, **one),
        variable("query", "time", "시간 컬럼", TIME_COLUMNS, f"시간 범위를 적용할 컬럼입니다. Index가 있는 컬럼을 먼저 선택합니다. '{NO_TIME}'이면 시간과 관계없이 조회합니다.", **one),
        variable("query", "data", "", json_source(), hide=2, skipUrlSync=True, **one),
        variable("textbox", "find", "검색", "", "JSON 전체에서 이 문자열이 포함된 문서만 조회합니다.", current={"text": "", "value": ""}),
        variable("custom", "limit", "최대 건수", "100, 500, 1000, 5000", "가장 최근 문서부터 이 건수까지만 조회합니다.", current={"text": "500", "value": "500"}, **one),
        variable("query", "key", "분석할 Key", names("", "key <> 'level', count(DISTINCT value) NOT BETWEEN 2 AND 20, count(*) DESC, count(DISTINCT value)"), "'값 분포'와 '건수 추이'에 표시할 Key입니다.", refresh=2, **one),
        variable("query", "number", "숫자 Key", names("WHERE type = 'number' ", "count(*) DESC, count(DISTINCT value) DESC"), "'추이' 그래프에 표시할 숫자 Key입니다.", refresh=2, **one),
        variable("textbox", "doc", "", "", hide=2, current={"text": "", "value": ""})]
    return d


JSON_HELP = """#### 내 데이터로 바꾸기
1. **PostgreSQL**에서 DB를 선택합니다.
2. **JSON 데이터**에서 테이블과 컬럼을 선택합니다. JSONB 또는 JSON 컬럼이 있고 조회 권한이 있는 테이블만 표시됩니다.
3. **시간 컬럼**을 선택합니다. 데이터가 많은 테이블이라면 Index가 있는 컬럼을 사용하세요.

이 상태를 저장하려면 오른쪽 위 **Edit**(편집)을 누르고 **Save as copy**(사본으로 저장)로 저장합니다.

#### 직접 패널을 만들 때 쓰는 SQL
`app_log` 테이블의 `detail` 컬럼에 JSON이 있는 경우입니다.

| 목적 | SQL |
| --- | --- |
| 값 꺼내기 | `detail->>'level'` |
| 안쪽 값 꺼내기 | `detail#>>'{request,path}'` |
| 숫자로 변환 | `(detail->>'duration_ms')::numeric` |
| 조건 검색 | `WHERE detail @> '{"level": "ERROR"}'` |
| Key - Value로 펼치기 | `SELECT key, value FROM app_log, jsonb_each_text(detail)` |
| 배열 펼치기 | `SELECT jsonb_array_elements_text(detail->'tags') FROM app_log` |

`@>` 조건은 아래 Index를 만들면 빨라집니다.

```sql
CREATE INDEX ON app_log USING gin (detail jsonb_path_ops);
```

#### SQL 없이 컬럼으로 펼치기
패널 편집 화면의 **Transformations**(변환)에서 **Extract fields**(필드 추출)를 추가하고, **Source**에 JSON 컬럼, **Format**에 JSON을 선택합니다. 이 대시보드의 'Key별 컬럼' 패널이 이 방법으로 만든 예시입니다."""

os.makedirs(OUT, exist_ok=True)
for name, board in (("redis", redis()), ("postgresql", postgres()), ("servers", servers()), ("json", documents())):
    with open(os.path.join(OUT, name + ".json"), "w", encoding="utf-8") as f:
        json.dump(board, f, ensure_ascii=False, indent=2)
        f.write("\n")
    n = [p for p in board["panels"] if p["type"] != "row"] + [q for p in board["panels"] for q in p.get("panels", [])]
    print(name, len(n), "panels")
