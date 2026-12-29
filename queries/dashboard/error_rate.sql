-- Grafana panel "Error rate": the share of public requests that ended with a server error.
-- It reads the load balancer's log, because a request that never reaches a pod is in no other log.
WITH requests AS (
  -- BigQuery can receive the same line twice. This keeps one copy of each.
  SELECT * FROM `platform_logs.requests`
  WHERE $__timeFilter(timestamp)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY timestamp, insertId) = 1
)
SELECT
  TIMESTAMP_TRUNC(timestamp, MINUTE) AS time,
  100 * COUNTIF(httpRequest.status >= 500 AND resource.labels.backend_service_name LIKE '%-events-api-%') / COUNT(*) AS events_api,
  100 * COUNTIF(httpRequest.status >= 500 AND resource.labels.backend_service_name LIKE '%-quotes-api-%') / COUNT(*) AS quotes_api,
  -- Google answers with an error by itself while a new version is not connected yet.
  100 * COUNTIF(httpRequest.status >= 500 AND resource.labels.backend_service_name LIKE '%-gw-serve500-%') / COUNT(*) AS not_connected_yet
FROM requests
GROUP BY time
ORDER BY time
