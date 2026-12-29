-- How fast are the answers? The target is 99% within 100 ms, so p99 should stay below 100.
-- This is the time inside the service. The load balancer adds a little to it.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  jsonPayload.service,
  jsonPayload.method,
  jsonPayload.route,
  COUNT(*) AS requests,
  ROUND(APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(50)], 1) AS p50_ms,
  ROUND(APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(95)], 1) AS p95_ms,
  ROUND(APPROX_QUANTILES(jsonPayload.duration_ms, 100)[OFFSET(99)], 1) AS p99_ms,
  ROUND(100 * COUNTIF(jsonPayload.duration_ms <= 100) / COUNT(*), 2) AS percent_within_target
FROM logs
WHERE jsonPayload.kind = 'request'
  -- Only the autoscaling test uses this address, and it is slow on purpose.
  AND jsonPayload.route != '/load'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY service, method, route
ORDER BY p99_ms DESC;
