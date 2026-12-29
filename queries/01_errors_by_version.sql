-- Which version is failing? Compares the server error rate of every version and release slot.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  jsonPayload.service,
  jsonPayload.version,
  jsonPayload.release_slot,
  COUNT(*) AS requests,
  COUNTIF(jsonPayload.status >= 500) AS server_errors,
  ROUND(100 * COUNTIF(jsonPayload.status >= 500) / COUNT(*), 2) AS error_percent
FROM logs
WHERE jsonPayload.kind = 'request'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY service, version, release_slot
ORDER BY error_percent DESC, requests DESC;
