# k8s-observability

Минимальный, но гибкий Helm-чарт: OpenObserve + два OpenTelemetry Collector'а.
В кластере появляются ровно три типа подов.

| Компонент | Тип | Реплик | Задачи |
|---|---|---|---|
| `openobserve` | StatefulSet | 1 | приём OTLP (logs/metrics/traces), хранение на PVC, UI, поиск, дашборды |
| `<release>-otel-agent` | DaemonSet | по 1 на ноду | логи контейнеров (`/var/log/pods`), CPU/RAM подов и нод (kubelet :10250), OTLP-приёмник для приложений |
| `<release>-otel-cluster` | Deployment | строго 1 | события Kubernetes API (`events.k8s.io`), счётчики и состояния кластера (`k8s_cluster`) |

## Архитектура

```
                    ┌─────────────────────────────┐
 file_log ───┐      │  otel-agent (DaemonSet)      │
 kubelet_stats ─────┤  logs / metrics / traces     ├──┐
 otlp (apps) ─┘     └─────────────────────────────┘  │   stream-name
                                                     │   k8s_logs / k8s_metrics
                                                     │   k8s_traces
                    ┌─────────────────────────────┐  │
 k8s_cluster ───────┤  otel-cluster (Deployment)   ├──┤   k8s_metrics / k8s_events
 k8sobjects  ───────┤  events / cluster metrics    ├──┘
                    └─────────────────────────────┘
                                                     ▼
                                        ┌──────────────────────┐
                                        │ openobserve          │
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

## Установка

Скопируйте пример значений и поправьте его под себя:

```bash
cp values.example.yml values.local.yml
$EDITOR values.local.yml        # кластер, пароль, StorageClass, ресурсы

helm upgrade --install observability . -n observability --create-namespace \
  -f values.local.yml
```

`values.local.yml` держите вне git (он уже в `.gitignore`). Все доступные ключи
с комментариями — в `values.yaml`, готовый набор override'ов — в
`values.example.yml`.

Зависимости (`openobserve-standalone` и `opentelemetry-collector`) уже лежат в
`charts/*.tgz`, поэтому сеть для установки не нужна. Обновить зависимости:

```bash
helm dependency update   # требует доступа к charts.openobserve.ai и GitHub Pages
```

Минимальный вариант без своего файла (пароль передаётся флагом):

```bash
helm install observability . -n observability --create-namespace \
  --set openobserve.auth.ZO_ROOT_USER_PASSWORD='<strong-password>'
```

Проверить, что поднялось:

```bash
kubectl -n observability get sts,ds,deploy,pods
```

## Доступ к UI

По умолчанию Ingress выключен:

```bash
kubectl -n observability port-forward svc/openobserve 5080:5080
# http://localhost:5080
```

Логин — `openobserve.auth.ZO_ROOT_USER_EMAIL` (по умолчанию `admin@example.com`),
пароль можно достать из секрета:

```bash
kubectl -n observability get secret openobserve \
  -o jsonpath='{.data.ZO_ROOT_USER_PASSWORD}' | base64 -d
```

Пример включения Ingress — в комментариях к `openobserve.ingress` в
`values.yaml`. Учтите: при включённом Ingress чарт OpenObserve дополнительно
создаёт `blocked-metrics` Deployment (nginx, закрывающий публичный `/metrics`),
то есть подов станет на один тип больше.

## Что и куда пишется

| Сигнал | Источник | Стрим по умолчанию |
|---|---|---|
| логи контейнеров + OTLP-логи приложений | `otel-agent` | `k8s_logs` |
| метрики подов/нод + OTLP-метрики приложений | `otel-agent` | `k8s_metrics` |
| события Kubernetes | `otel-cluster` | `k8s_events` |
| cluster-метрики | `otel-cluster` | `k8s_metrics` |
| трейсы приложений | `otel-agent` | `k8s_traces` |

Каждый сигнал уходит своим экспортёром с заголовком `stream-name`, поэтому
таблицы в OpenObserve предсказуемы. Имена переопределяются:

```yaml
global:
  streams:
    logs: prod_logs
    metrics: prod_metrics
    events: prod_events
    traces: prod_traces
```

## Отправка телеметрии из приложений

Коллектор-агент принимает OTLP на каждой ноде:

```
<release>-otel-agent.<namespace>.svc:4317   # gRPC
<release>-otel-agent.<namespace>.svc:4318   # HTTP
```

Также включён `hostPort`, поэтому с самой ноды доступны `localhost:4317/4318`.
Kubernetes-метаданные (`k8s.namespace.name`, `k8s.pod.name`, ...) добавляются
автоматически.

## Внешний OpenObserve (SaaS или отдельный кластер)

```yaml
# examples/values-external.yaml
openobserve:
  enabled: false

global:
  openobserve:
    url: https://api.openobserve.ai
    organization: my-org
  otlpAuth:
    existingSecret: openobserve-cloud-auth   # Secret с ключом OO_AUTH
```

```bash
kubectl -n observability create secret generic openobserve-cloud-auth \
  --from-literal=OO_AUTH='Basic <base64(email:password)>'
helm install observability . -n observability -f examples/values-external.yaml
```

Вместо Secret можно передать заголовок напрямую:
`--set global.otlpAuth.authorization='Bearer <ingest-token>'`.

## Основные настройки

| Ключ | По умолчанию | Описание |
|---|---|---|
| `global.clusterName` | `kubernetes` | значение `k8s.cluster.name` во всех сигналах |
| `global.openobserve.url` | `http://openobserve:5080` | базовый URL API без `/api/<org>` |
| `global.openobserve.organization` | `default` | организация-получатель |
| `global.otlpAuth.*` | | Secret/заголовок авторизации для коллекторов |
| `openobserve.persistence.size` | `20Gi` | размер PVC |
| `openobserve.resources` | `250m/1Gi → 2/2Gi` | ресурсы OpenObserve |
| `openobserve.config.ZO_COMPACT_DATA_RETENTION_DAYS` | `30` | максимальный срок хранения |
| `openobserve.ingress.enabled` | `false` | публикация UI |
| `otel-agent.presets.logsCollection.storeCheckpoints` | `false` | чекпоинты файловых логов (нужен root) |
| `otel-agent.presets.hostMetrics.enabled` | `false` | метрики хостов (CPU/диск/сеть нод) |
| `otel-agent.tolerations` | `[{operator: Exists}]` | сбор со всех нод, включая tainted |
| `otel-cluster.replicaCount` | `1` | не увеличивать: события начнут дублироваться |

Оба коллектора собраны на `alternateConfig`, то есть в их конфиге нет лишних
ресиверов и debug-экспортёра. Чтобы добавить свои процессоры/экспортёры,
дописывайте `otel-agent.alternateConfig.*` и `otel-cluster.alternateConfig.*`
(пресеты автоматически добавят нужные ресиверы, тома и RBAC).

## Безопасность

* По умолчанию коллекторы ходят в OpenObserve под root-пользователем (Basic
  auth). Для production лучше создать ingest token в OpenObserve (IAM → Tokens)
  и передать его: `--set global.otlpAuth.authorization='Bearer <token>'`.
* Смените `openobserve.auth.ZO_ROOT_USER_PASSWORD` до установки. Пароль хранится
  в Secret/openobserve, заголовок авторизации — в Secret/openobserve-otlp-auth.
  Меняйте пароль через values + `helm upgrade` (а не только в UI), затем
  перезапустите коллекторы:
  `kubectl rollout restart ds/<release>-otel-agent deploy/<release>-otel-cluster`.
* Если используете `openobserve.auth.existingRootUserSecret`, чарт не может
  прочитать пароль из вашего секрета: задайте
  `global.otlpAuth.authorization` или `global.otlpAuth.existingSecret` вручную.

## Sizing и retention

* OpenObserve: для небольшого кластера хватает 1–2 CPU и 2 GiB; при росте
  нагрузки увеличьте `openobserve.resources` и `openobserve.persistence.size`.
  Для больших объёмов данных используйте S3/MinIO через родные ключи сабчарта
  (`openobserve.config.ZO_S3_*`, `openobserve.minio.enabled`).
* Агент: `512Mi` лимита достаточно для типового кластера; при включении
  `hostMetrics` и чекпоинтов добавьте памяти.
* Retention задаётся глобально через `ZO_COMPACT_DATA_RETENTION_DAYS` и/или
  отдельно для стрима в UI OpenObserve.

## CI/CD (GitLab)

В корне лежит готовый [`.gitlab-ci.yml`](.gitlab-ci.yml):

| Стадия | Что делает |
|---|---|
| `validate` | `helm lint --strict`, `helm template`, `kubeconform` по отрендеренным манифестам |
| `publish` | `helm package` и push в OCI GitLab Container Registry: `oci://${CI_REGISTRY_IMAGE}/charts` |
| `deploy` | ручной `helm upgrade --install` из OCI-чарта (только default branch) |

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
openobserve:
  auth:
    ZO_ROOT_USER_PASSWORD: "<password>"
```

Требования: включён Container Registry проекта; перед релизом поднят `version`
в `Chart.yaml` (GitLab не перезаписывает существующий OCI-тег); deploy-джоб
запускается вручную на protected default branch.

Только валидация (без push и кластера) — команды из следующего раздела.

## Проверка чарта

```bash
helm lint . --strict -f values.example.yml
helm template observability . -n observability -f values.example.yml \
  | grep -E '^kind: (StatefulSet|DaemonSet|Deployment)'
helm template observability . -n observability --set openobserve.enabled=false
```

Последняя команда проверяет режим с внешним OpenObserve: StatefulSet и Secret
с паролем не должны рендериться.
