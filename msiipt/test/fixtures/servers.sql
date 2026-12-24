-- Made-up servers in the shape that the server dashboard reads: a table per day, a row per server, metric and minute,
-- times as KST wall-clock times. 125 servers, of which web007 is busy, was010 has a full disk and web020 stopped
-- reporting three hours ago.
\set ON_ERROR_STOP 1
CREATE TABLE hosts AS
  SELECT 'web' || to_char(i, 'FM000') AS host_name, i AS n FROM generate_series(1, 63) i
  UNION ALL SELECT 'was' || to_char(i, 'FM000'), 100 + i FROM generate_series(1, 62) i;
CREATE TABLE metrics (mkey varchar(256), base float8, swing float8);
INSERT INTO metrics VALUES
  ('System#CPU Usage#CPU##', 30, 10), ('System#Memory Usage#Memory##', 50, 5), ('System#Disk I/O Busy#Disk##', 12, 6),
  ('System#Filesystem Usage#Filesystem#/proj#', 45, 1), ('System#Filesystem Usage#Filesystem#/log#', 55, 1),
  ('System#Process Count#Process##', 300, 20);

CREATE FUNCTION kst() RETURNS timestamp LANGUAGE sql AS $f$ SELECT date_trunc('minute', now() AT TIME ZONE 'Asia/Seoul') $f$;
CREATE FUNCTION fill(since timestamp, until timestamp, step interval) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE day date; name text;
BEGIN
  FOR day IN SELECT generate_series(since::date, until::date, interval '1 day') LOOP
    name := 'history_' || to_char(day, 'YYYYMMDD');
    IF to_regclass(name) IS NULL THEN
      EXECUTE format('CREATE TABLE %I (host_name varchar(64) NOT NULL, mkey varchar(256) NOT NULL, create_date timestamp NOT NULL, value numeric, PRIMARY KEY (host_name, mkey, create_date))', name);
    END IF;
    EXECUTE format($q$INSERT INTO %I SELECT h.host_name, m.mkey, at, round((CASE
          WHEN h.host_name = 'web007' AND m.mkey LIKE '%%CPU%%' THEN 97
          WHEN h.host_name = 'was010' AND m.mkey LIKE '%%/log#' THEN 96
          ELSE m.base * (0.8 + h.n %% 5 * 0.1) + m.swing * sin(extract(epoch FROM at) / 3000 + h.n) END)::numeric, 1)
        FROM hosts h, metrics m, generate_series($1, $2, $3) at
        WHERE at::date = $4 AND (h.host_name <> 'web020' OR at < kst() - interval '3 hours')
        ON CONFLICT DO NOTHING$q$, name) USING since, until, step, day;
  END LOOP;
END $f$;
SELECT fill(kst() - interval '26 hours', kst(), '5 minutes');
SELECT fill(kst() - interval '20 minutes', kst(), '1 minute');

CREATE ROLE reader LOGIN PASSWORD 'reader-pass';
GRANT SELECT ON ALL TABLES IN SCHEMA public TO reader;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO reader;
