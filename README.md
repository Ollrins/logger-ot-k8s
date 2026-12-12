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

## Структура

logger-ot/
├── README.md                      # Документация проекта
├── .gitignore                     # Исключения (tfstate, cache, secrets)
├── deploy-all.sh                  # Идемпотентный скрипт развертывания
│
├── ansible/
│   ├── playbook-rocky.yml         # Ansible: установка K8s на Rocky Linux
│   ├── otel-stack.yaml            # Манифест: OTel Collector + Jaeger + Loki
│   └── promtail.yaml              # DaemonSet Promtail для сбора логов
│
├── app-ot/
│   ├── app.py                     # Flask-приложение с OpenTelemetry
│   ├── Dockerfile                 # Сборка образа
│   ├── requirements.txt           # Python-зависимости
│   └── app-deployment.yaml        # Deployment + Service + Ingress
│
└── live/
    └── dev/
        ├── env.hcl                # Общие переменные окружения (регион, folder_id)
        ├── iam/
        │   └── terragrunt.hcl     # IAM: сервисный аккаунт, роли
        └── infra/
            ├── terragrunt.hcl     # Инфраструктура: ВМ, VPC, Security Groups
            └── .terraform.lock.hcl # Фиксация версий провайдеров
            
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
NAT через бастион — типовой паттерн для облачных кластеров без публичных IP на нодах
Фиксированные NodePort (3000/9090/3100) — детерминированные правила iptables
Идемпотентность — Ansible проверяет состояние (stat: path), bash использует inventory.ini как SSoT
## Лицензия
MIT. Учебный/демонстрационный проект.
