#!/bin/bash
set -e

cd "$(dirname "$0")"

docker network create nginxlab 2>/dev/null || true

docker rm -f b1 b2 proxy 2>/dev/null || true

docker run -d --name b1 --network nginxlab \
  -v "$PWD/html1:/usr/share/nginx/html:ro" nginx:1.27

docker run -d --name b2 --network nginxlab \
  -v "$PWD/html2:/usr/share/nginx/html:ro" nginx:1.27

sleep 2

docker run -d --name proxy --network nginxlab -p 8080:80 \
  -v "$PWD/nginx.conf:/etc/nginx/nginx.conf:ro" nginx:1.27

sleep 2

docker ps --filter name=b --format 'table {{.Names}}\t{{.Status}}'
docker ps --filter name=proxy --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

echo
echo '=== 生效中的 upstream ==='
docker exec proxy nginx -T 2>/dev/null | sed -n '/upstream backend/,/}/p'

echo
echo '=== 轮询 12 次 ==='
for i in $(seq 12); do curl -s http://127.0.0.1:8080; done | sort | uniq -c
