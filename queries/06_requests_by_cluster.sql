-- Which cluster answered, minute by minute? During a failover, one column drops to zero and the
-- other one takes over.
WITH logs AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.stdout`
  WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  TIMESTAMP_TRUNC(timestamp, MINUTE) AS minute,
  resource.labels.cluster_name,
  COUNT(*) AS requests,
  COUNTIF(jsonPayload.status >= 500) AS server_errors
FROM logs
WHERE jsonPayload.kind = 'request'
  AND NOT IFNULL(jsonPayload.test_transaction, FALSE)
GROUP BY minute, cluster_name
ORDER BY minute DESC, cluster_name
LIMIT 50;
