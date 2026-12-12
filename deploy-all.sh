#!/bin/bash
set -euo pipefail
trap 'echo "❌ Ошибка в строке $LINENO"' ERR

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH_KEY="/home/Ollrins/key"
SSH_USER="Ollrins"
SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o LogLevel=ERROR)
GRAFANA_PASSWORD="${GRAFANA_PASSWORD:-$(openssl rand -hex 12)}"
G_PORT=31089
P_PORT=30090
L_PORT=31100

echo "[1/7] Инфраструктура"
cd "$BASE_DIR/live/dev/iam" && terragrunt apply -auto-approve >/dev/null
cd "$BASE_DIR/live/dev/infra" && terragrunt apply -auto-approve >/dev/null

BASTION_PUB=$(terragrunt output -raw bastion_public_ip)
INGRESS_PUB=$(terragrunt output -raw ingress_public_ip)
MONITORING_PRIV=$(terragrunt output -raw monitoring_private_ip)
MASTER_PRIV=$(terragrunt output -json master_private_ips | grep -oE '([0-9]+\.){3}[0-9]+' | head -1)
WORKERS=$(terragrunt output -json worker_private_ips | grep -oE '([0-9]+\.){3}[0-9]+')
WORKER1_PRIV=$(echo "$WORKERS" | head -1)

echo "[2/7] SSH config и inventory"
mkdir -p ~/.ssh ~/.kube
cat > ~/.ssh/config.bastion << SSHCFG
Host bastion
    HostName $BASTION_PUB
    User $SSH_USER
    IdentityFile $SSH_KEY
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
Host 192.168.10.* 192.168.20.*
    User $SSH_USER
    IdentityFile $SSH_KEY
    ProxyJump bastion
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
SSHCFG
chmod 600 ~/.ssh/config.bastion
grep -q "Include.*config.bastion" ~/.ssh/config 2>/dev/null || echo "Include ~/.ssh/config.bastion" >> ~/.ssh/config

cd "$BASE_DIR/ansible"
{
  echo "[masters]"
  echo "master ansible_host=$MASTER_PRIV"
  echo "[workers]"
  i=1
  for ip in $WORKERS; do echo "worker$i ansible_host=$ip"; i=$((i+1)); done
  cat << INV
[monitoring]
monitoring-node ansible_host=$MONITORING_PRIV
[k8s_cluster:children]
masters
workers
[all:vars]
ansible_user=$SSH_USER
ansible_ssh_private_key_file=$SSH_KEY
ansible_python_interpreter=/usr/bin/python3
INV
} > inventory.ini

echo "[3/7] NAT и проброс портов на бастионе"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$BASTION_PUB" "
  set -e
  sudo dnf install -y -q iptables iptables-services
  sudo systemctl disable --now kubelet 2>/dev/null || true
  echo 'net.ipv4.ip_forward=1' | sudo tee /etc/sysctl.d/99-nat.conf >/dev/null
  sudo sysctl -q -w net.ipv4.ip_forward=1
  sudo iptables -P FORWARD ACCEPT
  sudo iptables -F FORWARD
  sudo iptables -t nat -F PREROUTING
  sudo iptables -t nat -F POSTROUTING
  for net in 192.168.10.0/24 192.168.20.0/24; do
    sudo iptables -t nat -A POSTROUTING -s \$net ! -d 192.168.0.0/16 -j MASQUERADE
  done
  forward() {
    sudo iptables -t nat -A PREROUTING -p tcp --dport \$1 -j DNAT --to-destination \$2:\$3
    sudo iptables -t nat -A POSTROUTING -p tcp -d \$2 --dport \$3 -j MASQUERADE
  }
  forward 6443 $MASTER_PRIV 6443
  forward 3000 $WORKER1_PRIV $G_PORT
  forward 9090 $WORKER1_PRIV $P_PORT
  forward 3100 $WORKER1_PRIV $L_PORT
  sudo iptables-save | sudo tee /etc/sysconfig/iptables >/dev/null
  sudo systemctl enable iptables
"

echo "[4/7] Kubernetes"
ansible-playbook -i inventory.ini playbook-rocky.yml

echo "[5/7] kubeconfig, Flannel, Ingress"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$MASTER_PRIV" "sudo cat /etc/kubernetes/admin.conf" > ~/.kube/config
chmod 600 ~/.kube/config
kubectl config set-cluster kubernetes --server="https://$BASTION_PUB:6443" --tls-server-name=kubernetes
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
kubectl wait --for=condition=Ready nodes --all --timeout=300s

MON_NODE=$(ssh "${SSH_OPTS[@]}" "$SSH_USER@$MONITORING_PRIV" hostname)
kubectl label node "$MON_NODE" node-role=monitoring --overwrite

helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  -n ingress-nginx --create-namespace \
  --set controller.kind=DaemonSet --set controller.hostNetwork=true \
  --set controller.dnsPolicy=ClusterFirstWithHostNet \
  --set controller.service.type=ClusterIP --wait --timeout 10m

echo "[6/7] Стек и приложение"
cd "$BASE_DIR"
kubectl apply -f ansible/otel-stack.yaml
kubectl apply -f ansible/promtail.yaml
kubectl patch svc loki -n monitoring -p "{\"spec\":{\"type\":\"NodePort\",\"ports\":[{\"port\":3100,\"nodePort\":$L_PORT}]}}"
docker buildx build --platform linux/amd64 --push --provenance=false --sbom=false -t ollrins/logger-ot:v1.0.2 app-ot
kubectl apply -f app-ot/app-deployment.yaml

echo "[7/7] Мониторинг"
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  -n monitoring \
  --set grafana.service.type=NodePort --set grafana.service.nodePort=$G_PORT \
  --set prometheus.service.type=NodePort --set prometheus.service.nodePort=$P_PORT \
  --set-string grafana.adminPassword="$GRAFANA_PASSWORD" \
  --wait --timeout 10m

kubectl apply -f - << 'DS'
apiVersion: v1
kind: ConfigMap
metadata:
  name: grafana-datasources
  namespace: monitoring
  labels:
    grafana_datasource: "1"
data:
  datasources.yaml: |-
    apiVersion: 1
    datasources:
      - name: Loki
        type: loki
        uid: loki
        url: http://loki.monitoring.svc.cluster.local:3100
        access: proxy
        jsonData:
          derivedFields:
            - name: TraceID
              datasourceUid: jaeger
              matcherRegex: "trace_id=(\\w+)"
              url: "$${__value.raw}"
      - name: Jaeger
        type: jaeger
        uid: jaeger
        url: http://jaeger.monitoring.svc.cluster.local:16686/jaeger
        access: proxy
        jsonData:
          tracesToLogs:
            datasourceUid: loki
            filterByTraceID: true
DS
kubectl rollout restart deployment kube-prometheus-stack-grafana -n monitoring

echo "✅ Готово"
echo "Приложение: http://$INGRESS_PUB/logger"
echo "Jaeger:     http://$INGRESS_PUB/jaeger"
echo "Grafana:    http://$BASTION_PUB:3000  (admin / $GRAFANA_PASSWORD)"
echo "Prometheus: http://$BASTION_PUB:9090"
echo "Loki:       http://$BASTION_PUB:3100/ready"
