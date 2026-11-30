# Nginx 反向代理与负载均衡实验

## 解决什么问题

单装一个 nginx 只会返回默认页。真实运维要回答三个问题：
请求怎么分给多台后端、一台后端挂了用户会不会报错、故障恢复后流量会不会自动回来。

## 环境

- Debian 13 虚拟机（opslab），Docker
- 三个容器，同一自定义网络 `nginxlab`
- b1 / b2 各挂一个静态页，内容分别是 `<h1>backend 1</h1>`、`<h1>backend 2</h1>`
- proxy 把宿主 8080 映射到容器 80，配置文件以只读方式挂进 `/etc/nginx/nginx.conf`

本机没有 compose 插件（`docker compose` 报 `unknown shorthand flag`），所以全部用 `docker run` 起。

## 目录

```
nginx/
├── nginx.conf          完整主配置（不是 conf.d 片段）
├── html1/index.html    backend 1
├── html2/index.html    backend 2
├── screenshots/        四张实测截图
├── run.sh              一键起容器并验证
└── README.md
```

## 跑法

```bash
bash run.sh
curl -s http://127.0.0.1:8080
```

## 五段实测

### 1. 默认轮询

12 次请求得到 6:6，两台交替。

worker 数会影响观感：nginx **每个 worker 各有一份轮询计数器**，
`worker_processes` 大于 1 时，"交替"看起来会不规律。改成 1 之后才是严格的 1-2-1-2。

### 2. ip_hash 会话保持

加 `ip_hash;` 后 8 次请求全部落在 backend 1。

但这条**只在单 worker 下成立**——哈希表也是每个 worker 一份，多 worker 时同一个客户端
会被分到不同后端，粘性就失效了。这也是生产上更常用 sticky cookie 或一致性哈希的原因。

### 3. 健康检查与摘除

upstream 里配 `max_fails=2 fail_timeout=10s`，然后 `docker stop b1`：

- 客户端 6 次全部拿到 backend 2 的页面
- 访问日志显示 `upstream=172.19.0.3:80 status=200`

说明 nginx 默认的 `proxy_next_upstream error timeout` 会在连不上时自动换下一台重试，
**用户看到的是"慢一点"，不是 502**。

### 4. 权重分流

给 b1 加 `weight=3`，8 次请求得到 6:2。

权重不是概率，是**固定比例**：每 4 个请求里 b1 拿 3 个。用途是机器配置不同
（8 核 vs 2 核）时按算力分配流量。

### 5. 故障恢复不是立即生效

`docker start b1` 之后连打 30 次，全部落 backend 1，一度以为是权重没删干净。
实际是 b2 曾在某次请求里被判失败，进入了 `fail_timeout` 的冷却期，而我们的测试都挤在
这几秒内完成，所以一次都没碰到它。

`docker restart proxy` 清空运行期状态后，12 次回到 6:6。

结论：nginx 的健康检查是**被动的**——只在有请求时才探活，冷却窗内的后端不会被尝试。

## 踩过的坑

**1. 日志文件是软链，`tail` 会卡住**

官方镜像的 `/var/log/nginx/access.log`、`error.log` 是 `/dev/stdout`、`/dev/stderr` 的软链，
`docker exec ... tail` 会一直等 EOF。正确读法：

```bash
docker logs --tail 20 proxy 2>&1
```

**2. 访问日志和错误日志混在一个流里**

访问行是错误行的几十倍，所以看错误要先排除：

```bash
docker logs proxy 2>&1 | grep -viE '"(GET|HEAD)' | tail -20
```

**3. `upstream` 里的容器名只在「启动」和「reload」时解析**

- 被引用的容器不在运行 → nginx 直接 `[emerg] host not found`，起不来
- reload 遇到这种情况会**静默失败**，老 worker 继续跑老配置（容易误以为改了生效）
- 运行期换 IP → nginx 不知道，继续往旧 IP 发

验证真正生效的配置只有一个办法：

```bash
docker exec proxy nginx -T 2>/dev/null | sed -n '/upstream backend/,/}/p'
```

**4. reload 有 worker 交接窗口**

reload 完立刻压测会同时命中新旧两个 worker，测出的分布不可信。等 2–3 秒再测；
改 upstream 相关配置时，`docker restart proxy` 比 `nginx -s reload` 可靠。

## 和 k8s 的关系

k8s 的 Service + readiness 探针解决的正是这里的两件事：**后端列表动态维护、探活主动进行**。
所以 k8s 里不需要关心后端 IP，也不需要手工控制启动顺序。
