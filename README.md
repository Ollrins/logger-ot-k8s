# 📡 logger-ot

Request Inspector с полным observability-стеком (OpenTelemetry, Jaeger, Loki, Prometheus, Grafana) в Kubernetes на Yandex Cloud.

Стенд создаётся одной командой и удаляется одной командой. Предназначен для учебы и демонстрации, не для продакшена.

## Архитектура

- **Yandex Cloud VPC** с двумя подсетями: публичной (192.168.10.0/24) и приватной (192.168.20.0/24)
- **Bastion VM** — единственная точка входа по SSH и K8s API, NAT для приватных нод
- **Kubernetes 1.29** (Rocky Linux 9): 1 master + 2 workers + 1 monitoring node
- **Ingress NGINX** на ingress-ноде через `hostNetwork` (без платного LB)
- **Flannel** CNI
- **Security groups** раздельные для бастиона, ingress-ноды и внутренних ВМ; админ-доступ ограничен IP запускающего

## Стек

| Компонент | Технология |
|-----------|-----------|
| IaC | Terragrunt + Terraform (Yandex Cloud provider) |
| Конфигурация | Ansible |
| Оркестрация | Kubernetes 1.29 + containerd |
| Трейсы | Jaeger + OTel Collector |
| Логи | Loki + Promtail |
| Метрики | Prometheus + kube-state-metrics + node-exporter |
| Визуализация | Grafana (дашборд назначается домашним, корреляция логов ↔ трейсов) |
| Приложение | Python Flask + OpenTelemetry SDK |

## 📁 Структура проекта

```
logger-otb/
├── README.md
├── .gitignore
├── deploy-all.sh              # единая точка входа
├── destroy.sh                 # удаление стенда
├── root.hcl                   # backend, provider, общие inputs
├── ansible/
│   ├── playbook-rocky.yml     # установка Kubernetes
│   ├── otel-stack.yaml        # OTel Collector, Jaeger, Loki
│   ├── promtail.yaml          # сбор логов подов
│   ├── set-home-dashboard.sh  # назначение домашнего дашборда
│   └── dashboards/
│       └── logger-ot-overview.json
├── app-ot/
│   ├── app.py
│   ├── Dockerfile
│   ├── requirements.txt
│   └── app-deployment.yaml
├── modules/
│   ├── iam/                   # сервис-аккаунт и статический ключ
│   └── infra/                 # VPC, ВМ, security groups, cloud-init
└── live/
    └── dev/
        ├── env.hcl
        ├── iam/
        │   └── terragrunt.hcl
        └── infra/
            └── terragrunt.hcl
```

### Ключевые файлы

| Файл | Назначение |
|------|-----------|
| `deploy-all.sh` | Запускает весь пайплайн: инфраструктура → Kubernetes → приложение → мониторинг → дашборд |
| `playbook-rocky.yml` | Идемпотентная установка Kubernetes через Ansible |
| `app.py` | Flask-приложение с инструментацией OpenTelemetry, экранированием вывода |
| `modules/infra/main.tf` | Облачная инфраструктура и security groups |
| `otel-stack.yaml` | OTel Collector, Jaeger и Loki в одном манифесте |
| `logger-ot-overview.json` | Обзорный дашборд: ноды, поды, нагрузка, логи, трассы |

## Требования

- `yc` CLI и файл ключа сервис-аккаунта `~/key.json`
- Terragrunt, Terraform 1.14
- Ansible 2.16+
- Helm 3, kubectl, Docker с `buildx`
- SSH-ключ `~/key` и `~/key.pub`
- Доступ в Docker Hub (образ `ollrins/logger-ot`)

## Настройка

Идентификаторы облака и каталога берутся из окружения, в коде их нет:

```bash
mkdir -p ~/.config
cat > ~/.config/yc.env << 'EOF'
export YC_CLOUD_ID=<your-cloud-id>
export YC_FOLDER_ID=<your-folder-id>
EOF
chmod 600 ~/.config/yc.env
```

Скрипты подхватывают этот файл автоматически.

## Быстрый старт

```bash
./deploy-all.sh
```

Админ-доступ (SSH, K8s API, Grafana, Jaeger) разрешается с вашего внешнего IP, который скрипт определяет сам. Если вы за VPN, задайте его вручную:

```bash
ADMIN_CIDR=1.2.3.4/32 ./deploy-all.sh
```

В конце скрипт выводит адреса:

```
✅ Готово
Приложение: http://<INGRESS_IP>/logger
Jaeger:     http://<INGRESS_IP>/jaeger        (только с ADMIN_CIDR)
Grafana:    http://<BASTION_IP>:3000          (admin / <пароль>)
Prometheus/Loki: через туннель через bastion (см. вывод скрипта)
```

Пароль Grafana генерируется при каждом запуске, либо задаётся переменной `GRAFANA_PASSWORD`.

Домашней страницей Grafana назначается дашборд **Logger-OT Overview**: ноды, поды, CPU, память, сеть, логи и трассы приложения.

## Удаление

```bash
./destroy.sh
```

Проверьте в консоли Yandex Cloud, что не осталось ВМ, дисков и IP-адресов.

## Ключевые решения

- **NAT через бастион** — типовой паттерн для облачных кластеров без публичных IP на нодах. NAT настраивается cloud-init при загрузке бастиона.
- **Фиксированные NodePort** (Grafana 31089, Prometheus 30090, Loki 31100) — детерминированные правила `iptables` и security group.
- **Prometheus и Loki закрыты от интернета** — доступ через `ssh -L`.
- **Trace ID в логах** — `trace_id=` в каждой строке логов связывает Loki и Jaeger через derived field.
- **Идемпотентность** — Ansible проверяет состояние (`stat`, `creates`), bash использует сгенерированный `inventory.ini`.
- **Секреты вне кода** — `cloud_id`/`folder_id` из окружения, пароль Grafana генерируется, ключи не попадают в state.

## Ограничения

- Версии Helm-чартов и Flannel зафиксированы, но при обновлении потребуется проверка.
- Loki и Jaeger хранят данные в памяти (без persistent volume), история теряется при перезапуске пода.
- Grafana открыта по HTTP без TLS: пароль идёт открытым текстом.
- Пересоздание бастиона меняет его публичный IP.
- Стенд рассчитан на короткие сеансы (до 24 часов): preemptible-ноды могут быть остановлены.

## Лицензия

MIT. Учебный и демонстрационный проект.
