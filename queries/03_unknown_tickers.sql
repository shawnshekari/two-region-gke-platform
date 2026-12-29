-- Which tickers do callers ask for that we do not have? A sudden rise usually means that a caller
-- has a fault, and a popular one may be worth adding.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  jsonPayload.symbol,
  COUNT(*) AS requests,
  MIN(timestamp) AS first_seen,
  MAX(timestamp) AS last_seen
FROM logs
WHERE jsonPayload.kind = 'unknown_symbol'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY symbol
ORDER BY requests DESC, symbol
LIMIT 20;
