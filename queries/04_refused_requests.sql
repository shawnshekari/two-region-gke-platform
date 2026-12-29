-- What are we refusing, and why? Many 401 answers can mean that someone is guessing keys.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  jsonPayload.service,
  CAST(jsonPayload.status AS INT64) AS status,
  CASE CAST(jsonPayload.status AS INT64)
    WHEN 401 THEN 'no valid API key'
    WHEN 403 THEN 'test transaction with a wrong key'
    WHEN 404 THEN 'unknown ticker or address'
    WHEN 409 THEN 'event ID already in use'
    WHEN 413 THEN 'request too large'
    WHEN 422 THEN 'invalid input'
    ELSE 'other'
  END AS reason,
  COUNT(*) AS requests
FROM logs
WHERE jsonPayload.kind = 'request'
  AND jsonPayload.status BETWEEN 400 AND 499
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY service, status, reason
ORDER BY requests DESC;
