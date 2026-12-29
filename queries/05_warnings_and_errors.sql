-- What went wrong most often? Groups warnings and errors by their message. The request log is left
-- out, because every failed request also has a line that explains the reason.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  severity,
  jsonPayload.service,
  jsonPayload.message,
  COUNT(*) AS times,
  MAX(timestamp) AS last_seen
FROM logs
WHERE severity IN ('WARNING', 'ERROR', 'CRITICAL')
  AND IFNULL(jsonPayload.kind, '') != 'request'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY severity, service, message
ORDER BY times DESC
LIMIT 20;
