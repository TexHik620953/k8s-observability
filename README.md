# k8s-observability

Минимальный, но гибкий Helm-чарт: OpenObserve + два OpenTelemetry Collector'а.
Все манифесты — свои шаблоны в этом репозитории, без внешних чартов и архивов.
В кластере появляются ровно три типа подов.

| Компонент | Тип | Реплик | Задачи |
|---|---|---|---|
| `<release>-openobserve` | StatefulSet | 1 | приём OTLP (logs/metrics/traces), хранение на PVC, UI, поиск, дашборды |
| `<release>-otel-agent` | DaemonSet | по 1 на ноду | логи контейнеров (`/var/log/pods`), CPU/RAM подов и нод (kubelet :10250), OTLP-приёмник для приложений |
| `<release>-otel-cluster` | Deployment | строго 1 | события Kubernetes API (`events.k8s.io`), счётчики и состояния кластера (`k8s_cluster`) |

## Архитектура

```
                    ┌─────────────────────────────┐
 file_log ───┐      │  <release>-otel-agent (DS)   │
 kubelet_stats ─────┤  logs / metrics / traces     ├──┐
 otlp (apps) ─┘     └─────────────────────────────┘  │   stream-name
                                                     │   k8s_logs / k8s_metrics
                                                     │   k8s_traces
                    ┌─────────────────────────────┐  │
 k8s_cluster ───────┤  <release>-otel-cluster      ├──┤   k8s_metrics / k8s_events
 k8sobjects  ───────┤  events / cluster metrics    ├──┘
                    └─────────────────────────────┘
                                                     ▼
                                        ┌──────────────────────┐
                                        │ <release>-openobserve│
                                        │ StatefulSet + PVC    │
                                        │ UI :5080  OTLP :5080 │
                                        └──────────────────────┘
```

Почему два коллектора:

* **DaemonSet** нужен, потому что логи контейнеров лежат на локальных дисках
  каждой ноды, а `kubeletstats` отдаёт метрики только с локального kubelet.
* **Deployment с 1 репликой** нужен, потому что события и cluster-метрики читаются
  из одного API-сервера. Если запустить эти ресиверы на каждой ноде, каждое
  событие запишется N раз и все агенты будут одновременно нагружать API-сервер.
  Поэтому `replicas` жёстко равен 1 и не вынесен в values.

## Совместимость

- **Kubernetes >= 1.24.** Шаблоны используют только стабильные API, доступные
  в 1.24 (`apps/v1`, `networking.k8s.io/v1`, `rbac.authorization.k8s.io/v1`).
- Kubernetes 1.24 — EOL (с мая 2023): чарт работает, но кластер не получает
  security-обновлений. По возможности обновите кластер.
- Helm 3.12+ (проверено на 3.22 и 4.2).
- 1.24+ не содержит dockershim. На containerd/CRI-O оставляйте
  `otelAgent.logs.mountDockerContainers: false` (по умолчанию). Если используете
  cri-dockerd, включите `true`, чтобы смонтировать `/var/lib/docker/containers`.
- Pod Security Admission в 1.24 работает (beta), но агенту нужен hostPath:
  `kubectl label ns observability pod-security.kubernetes.io/enforce=privileged`.
- Коллектор собран с более новым client-go, чем API 1.24. Используемые ресурсы
  (pods, nodes, events.k8s.io/v1, deployments, HPA v2 и т.д.) в 1.24 есть, но
  официальный skew не гарантирован — первый запуск лучше проверить в тестовом
  namespace.

## Установка

```bash
cp values.example.yml values.local.yml
$EDITOR values.local.yml        # кластер, пароль, StorageClass, ресурсы

helm upgrade --install observability . -n observability --create-namespace \
  -f values.local.yml
```

`values.local.yml` держите вне git (он уже в `.gitignore`). Все доступные ключи
с комментариями — в `values.yaml`, готовый набор override'ов — в
`values.example.yml`. Внешних зависимостей и `helm dependency update` больше нет.

Минимальный вариант без своего файла (пароль передаётся флагом):

```bash
helm install observability . -n observability --create-namespace \
  --set auth.password='<strong-password>'
```

Проверить, что поднялось:

```bash
kubectl -n observability get sts,ds,deploy,pods
```

## Доступ к UI

По умолчанию Ingress выключен:

```bash
kubectl -n observability port-forward svc/observability-openobserve 5080:5080
# http://localhost:5080
```

Логин — `auth.email` (по умолчанию `admin@example.com`), пароль:

```bash
kubectl -n observability get secret observability-openobserve \
  -o jsonpath='{.data.ZO_ROOT_USER_PASSWORD}' | base64 -d
```

Если задан `auth.existingSecret`, читайте пароль из своего секрета по ключу
`auth.passwordKey`.

Пример включения Ingress — в `values.example.yml`. При `ingress.enabled: true`
обязателен непустой список `hosts`, иначе рендер остановится с понятной ошибкой.

## Что и куда пишется

| Сигнал | Источник | Стрим по умолчанию |
|---|---|---|
| логи контейнеров + OTLP-логи приложений | `otel-agent` | `k8s_logs` |
| метрики подов/нод + OTLP-метрики приложений | `otel-agent` | стрим на каждое имя метрики (`k8s_pod_phase`, `kubelet_*`, ...) |
| события Kubernetes | `otel-cluster` | `k8s_events` |
| cluster-метрики | `otel-cluster` | стрим на каждое имя метрики (`k8s_deployment_desired`, ...) |
| трейсы приложений | `otel-agent` | `k8s_traces` |

Для логов, событий и трейсов имя таблицы задаёт заголовок `stream-name`.
OpenObserve для OTLP-метрик создаёт отдельный стрим на каждое имя метрики,
поэтому `streams.metrics` — только подсказка, а не имя таблицы. В UI смотрите
раздел **Metrics** и выбирайте нужную метрику.

Имена стримов логов/событий/трейсов можно переопределить:

```yaml
streams:
  logs: prod_logs
  metrics: prod_metrics
  events: prod_events
  traces: prod_traces
```

## Отправка телеметрии из приложений

Агент принимает OTLP на каждой ноде:

```
<release>-otel-agent.<namespace>.svc:4317   # gRPC
<release>-otel-agent.<namespace>.svc:4318   # HTTP
```

При `otelAgent.hostPort: true` (по умолчанию) те же порты доступны на самой
ноде: `<node-ip>:4317` / `localhost:4317`. Kubernetes-метаданные
(`k8s.namespace.name`, `k8s.pod.name`, ...) добавляются автоматически.

## Внешний OpenObserve (SaaS или отдельный кластер)

```yaml
# examples/values-external.yaml
openobserve:
  enabled: false

clusterName: production
openobserveUrl: https://api.openobserve.ai
organization: my-org

auth:
  otlp:
    existingSecret: openobserve-cloud-auth   # Secret с ключом OO_AUTH
```

```bash
kubectl -n observability create secret generic openobserve-cloud-auth \
  --from-literal=OO_AUTH='Basic <base64(email:password)>'
helm install observability . -n observability -f examples/values-external.yaml
```

Вместо Secret можно передать заголовок напрямую:
`--set auth.otlp.authorization='Bearer <ingest-token>'`.
Если `openobserve.enabled: false`, `openobserveUrl` обязателен — иначе рендер
остановится.

## Основные настройки

| Ключ | По умолчанию | Описание |
|---|---|---|
| `clusterName` | `kubernetes` | значение `k8s.cluster.name` во всех сигналах |
| `openobserveUrl` | `""` | базовый URL API; пусто = встроенный OpenObserve |
| `organization` | `default` | организация-получатель |
| `streams.*` | `k8s_*` | имена таблиц |
| `otlpEncoding` | `proto` | формат OTLP HTTP: `proto` или `json` |
| `auth.email` / `auth.password` | `admin@example.com` / `ChangeMe-123!` | root-пользователь OpenObserve (пароль обязан быть сильным) |
| `auth.existingSecret` | `""` | свой Secret с root-кредами |
| `auth.otlp.authorization` | `""` | заголовок для коллекторов; пусто = Basic |
| `auth.otlp.existingSecret` | `""` | свой Secret с ключом `OO_AUTH` |
| `openobserve.persistence.size` | `20Gi` | размер PVC |
| `openobserve.resources` | `250m/1Gi → 2/2Gi` | ресурсы OpenObserve |
| `openobserve.retentionDays` | `30` | максимальный retention, дни |
| `openobserve.config` | `{}` | любые `ZO_*` поверх минимального набора |
| `openobserve.extraEnv` | `[]` | env c `valueFrom` (S3-ключи и т.п.) |
| `openobserve.ingress.enabled` | `false` | публикация UI (нужен `hosts`) |
| `otelAgent.hostPort` | `true` | 4317/4318 на каждой ноде |
| `otelAgent.logs.enabled` | `true` | сбор логов контейнеров |
| `otelAgent.logs.mountDockerContainers` | `false` | монтировать `/var/lib/docker/containers` (только Docker/cri-dockerd) |
| `otelAgent.logs.storeCheckpoints` | `false` | чекпоинты логов (root + hostPath) |
| `otelAgent.logs.excludeNamespaces` | `[]` | не собирать логи из namespace |
| `otelAgent.kubeletMetrics.enabled` | `true` | метрики подов/нод с kubelet |
| `otelAgent.hostMetrics.enabled` | `false` | метрики самих нод |
| `otelAgent.tolerations` | `[{operator: Exists}]` | сбор со всех нод, включая tainted |
| `otelCluster.events.enabled` | `true` | события Kubernetes |
| `otelCluster.clusterMetrics.enabled` | `true` | cluster-метрики |

Коллекторы собраны из собственных шаблонов, без лишних ресиверов и
debug-экспортёра. Для нестандартных процессоров/пайплайнов есть
`otelAgent.extraConfig` и `otelCluster.extraConfig`: карты домешиваются к
сгенерированному конфигу, списки (например, `service.pipelines.logs.processors`)
заменяются целиком. Пример — в `values.example.yml`.

## Безопасность

* Смените `auth.password` до установки. OpenObserve требует 8-128 символов,
  lowercase, uppercase, цифру и спецсимвол; чарт падает на рендере, если пароль
  слабее. Пароль хранится в Secret `<release>-openobserve`, заголовок
  авторизации — в `<release>-otlp-auth`.
* Для production лучше создать ingest token в OpenObserve (IAM → Tokens) и
  передать его: `--set auth.otlp.authorization='Bearer <token>'`.
* Если используете `auth.existingSecret`, чарт не может прочитать пароль из
  вашего секрета: задайте `auth.otlp.authorization` или
  `auth.otlp.existingSecret`.
* Агент монтирует hostPath (`/var/log/pods`, `/var/lib/docker/containers`,
  `/var/lib/otelcol` при чекпоинтах). Если в namespace включён Pod Security
  Admission, разрешите это:
  `kubectl label ns observability pod-security.kubernetes.io/enforce=privileged`.
* Меняйте пароль через values + `helm upgrade`, затем перезапустите коллекторы:
  `kubectl rollout restart ds/<release>-otel-agent deploy/<release>-otel-cluster`.
  Смена пароля только в UI сломает ingestion после рестарта подов.

## Sizing и retention

* OpenObserve: для небольшого кластера хватает 1–2 CPU и 2 GiB; при росте
  нагрузки увеличьте `openobserve.resources` и `openobserve.persistence.size`.
  Для больших объёмов используйте S3/MinIO через `openobserve.config` +
  `openobserve.extraEnv`, например:
  ```yaml
  openobserve:
    config:
      ZO_LOCAL_MODE_STORAGE: s3
      ZO_S3_PROVIDER: s3
      ZO_S3_BUCKET_NAME: o2-data
      ZO_S3_REGION_NAME: eu-central-1
    extraEnv:
      - name: ZO_S3_ACCESS_KEY
        valueFrom: {secretKeyRef: {name: o2-s3, key: access-key}}
      - name: ZO_S3_SECRET_KEY
        valueFrom: {secretKeyRef: {name: o2-s3, key: secret-key}}
  ```
* Агент: `512Mi` лимита достаточно для типового кластера; при включении
  `hostMetrics` и чекпоинтов добавьте памяти.
* Retention задаётся через `openobserve.retentionDays` и/или per-stream в UI.

## CI/CD (GitLab)

В корне лежит готовый [`.gitlab-ci.yml`](.gitlab-ci.yml):

| Стадия | Что делает |
|---|---|
| `validate` | `helm lint --strict`, `helm template`, `kubeconform` |
| `publish` | `helm package` и push в OCI GitLab Container Registry |
| `deploy` | ручной `helm upgrade --install` из OCI-чарта |

Переменные CI/CD (Settings → CI/CD → Variables):

| Переменная | Тип | Назначение |
|---|---|---|
| `KUBE_CONFIG` | File, protected | kubeconfig кластера для deploy |
| `VALUES_SECRET` | File, protected | секретные значения, перекрывают `values.example.yml` |
| `VALUES_FILE` | Variable | по умолчанию `values.example.yml` |
| `RELEASE_NAME` / `HELM_NAMESPACE` | Variable | по умолчанию `observability` |
| `KUBE_CONTEXT` | Variable | если в kubeconfig несколько контекстов |

Содержимое `VALUES_SECRET`:

```yaml
auth:
  password: "<password>"
```

Перед релизом поднимайте `version` в `Chart.yaml`: GitLab Container Registry не
перезаписывает существующий OCI-тег.

## Проверка чарта

```bash
helm lint . --strict -f values.example.yml
helm template observability . -n observability -f values.example.yml \
  | grep -E '^kind: (StatefulSet|DaemonSet|Deployment)'
helm template observability . -n observability \
  --set openobserve.enabled=false --set openobserveUrl=https://api.openobserve.ai \
  --set auth.otlp.authorization='Bearer test'
```

Последняя команда проверяет режим с внешним OpenObserve: StatefulSet и Secret
с паролем не должны рендериться.

## Если не работает

| Симптом | Что проверить |
|---|---|
| Pod `Pending`, PVC не создаётся | `kubectl get pvc,pv`; StorageClass |
| Агент падает с `permission denied` на `/var/log/pods` | PSA/привилегии namespace |
| В логах агента `403` от kubelet | `otelAgent.kubeletMetrics.enabled: false` или настройки авторизации kubelet |
| `401 Unauthorized` от OpenObserve | пароль/токен; после смены пароля перезапустите коллекторы |
| `no such host` для OpenObserve | `openobserve.enabled` и `openobserveUrl` |
| OpenObserve OOMKilled | поднять `openobserve.resources.limits.memory`, уменьшить retention |
