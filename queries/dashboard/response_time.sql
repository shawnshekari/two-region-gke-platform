-- Grafana panel "Response time": how long our services needed, for the typical (p50) and the slow
-- requests (p95 and p99). The way through the load balancer comes on top.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE $__timeFilter(timestamp)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  TIMESTAMP_TRUNC(timestamp, MINUTE) AS time,
  APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(50)] AS p50,
  APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(95)] AS p95,
  APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(99)] AS p99
FROM logs
WHERE jsonPayload.kind = 'request'
  -- Only the autoscaling test uses this address, and it is slow on purpose.
  AND jsonPayload.route != '/load'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY time
ORDER BY time
