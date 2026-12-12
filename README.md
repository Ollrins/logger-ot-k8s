# logger-ot-k8s
Демонстрация observability-стенда: VPC, NAT через бастион, Kubernetes, OpenTelemetry
# 📡 logger-ot

Request Inspector с полным observability-стеком (OpenTelemetry, Jaeger, Loki, Prometheus, Grafana) в Kubernetes на Yandex Cloud.

## Архитектура

- **Yandex Cloud VPC** с двумя приватными подсетями (192.168.10.0/24, 192.168.20.0/24)
- **Bastion VM** — единственная точка входа, NAT для приватных нод
- **Kubernetes 1.29** (Rocky Linux 9): 1 master + 2 workers + 1 monitoring node
- **Ingress** на Worker1 через `hostNetwork` (без платного LB)
- **Flannel** CNI, **NGINX Ingress Controller**

## Стек

| Компонент | Технология |
|-----------|-----------|
| IaC | Terragrunt + Terraform |
| Конфигурация | Ansible |
| Оркестрация | Kubernetes 1.29 + containerd |
| Трейсы | Jaeger + OTel Collector |
| Логи | Loki + Promtail |
| Метрики | Prometheus + kube-state-metrics |
| Визуализация | Grafana (с корреляцией логов ↔ трейсов) |
| Приложение | Python Flask + OpenTelemetry SDK |

## 📁 Структура проекта

```
logger-ot/
├── README.md
├── .gitignore
├── deploy-all.sh
├── ansible/
│   ├── playbook-rocky.yml
│   ├── otel-stack.yaml
│   └── promtail.yaml
├── app-ot/
│   ├── app.py
│   ├── Dockerfile
│   ├── requirements.txt
│   └── app-deployment.yaml
└── live/
    └── dev/
        ├── env.hcl
        ├── iam/
        │   └── terragrunt.hcl
        └── infra/
            ├── terragrunt.hcl
            └── .terraform.lock.hcl
```


### Ключевые файлы

| Файл | Назначение |
|------|-----------|
| `deploy-all.sh` | Единая точка входа — запускает весь пайплайн |
| `playbook-rocky.yml` | Идемпотентная установка Kubernetes через Ansible |
| `app.py` | Flask-приложение с инструментацией OpenTelemetry |
| `terragrunt.hcl` (infra) | Описание облачной инфраструктуры |
| `otel-stack.yaml` | Стек наблюдаемости в одном манифесте |
            
## Быстрый старт

```bash
# Требования: yc CLI, Terragrunt, Ansible 2.16+, Helm 3, Docker, SSH-ключ
./deploy-all.sh
..........
✅ Готово
Приложение: http://<INGRESS_IP>/logger
Jaeger:     http://<INGRESS_IP>/jaeger
Grafana:    http://<BASTION_IP>:3000  (admin / <пароль>)
Prometheus: http://<BASTION_IP>:9090
Loki:       http://<BASTION_IP>:3100/ready
```

## Ключевые решения


- **NAT через бастион** — типовой паттерн для облачных кластеров без публичных IP на нодах
- **Фиксированные NodePort** (3000/9090/3100) — детерминированные правила `iptables`
- **Trace ID в логах** 
- **Идемпотентность** — Ansible проверяет состояние (`stat: path`), bash использует `inventory.ini` как SSoT

## Лицензия
MIT. Учебный/демонстрационный проект.
