# ==========================================
# Сетевая инфраструктура (ДВЕ подсети)
# ==========================================

locals {
  internal_cidrs = ["192.168.10.0/24", "192.168.20.0/24"]
}

resource "yandex_vpc_network" "main" {
  name = var.network_name
}

# Публичная подсеть (bastion, ingress)
resource "yandex_vpc_subnet" "main" {
  name           = "${var.network_name}-public-${var.zone}"
  zone           = var.zone
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = ["192.168.10.0/24"]
}

# Приватная подсеть (master, worker2, monitoring) + route table через бастион
resource "yandex_vpc_route_table" "nat" {
  name       = "nat-via-bastion"
  network_id = yandex_vpc_network.main.id

  static_route {
    destination_prefix = "0.0.0.0/0"
    next_hop_address   = yandex_compute_instance.bastion.network_interface[0].ip_address
  }
}

resource "yandex_vpc_subnet" "private" {
  name           = "${var.network_name}-private-${var.zone}"
  zone           = var.zone
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = ["192.168.20.0/24"]
  route_table_id = yandex_vpc_route_table.nat.id
}

# ==========================================
# Security Group (для обеих подсетей)
# ==========================================

resource "yandex_vpc_security_group" "main" {
  name        = var.sg_name
  description = "Security group for Kubernetes cluster with bastion (dual subnet)"
  network_id  = yandex_vpc_network.main.id

  # Внутренний трафик между всеми нодами (обе подсети)
  ingress {
    protocol       = "ANY"
    description    = "Allow all traffic between VMs in both subnets"
    v4_cidr_blocks = local.internal_cidrs
    from_port      = 0
    to_port        = 65535
  }

  # SSH - из интернета (только для бастиона)
  ingress {
    protocol       = "TCP"
    description    = "Allow SSH from internet (bastion only)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 22
    to_port        = 22
  }

  # Kubernetes API - из интернета (пробрасывается через бастион)
  ingress {
    protocol       = "TCP"
    description    = "Allow Kubernetes API from internet (via bastion)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 6443
    to_port        = 6443
  }

  # Grafana - из интернета (пробрасывается через бастион)
  ingress {
    protocol       = "TCP"
    description    = "Allow Grafana from internet (via bastion)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 3000
    to_port        = 3000
  }

  # NodePort range - из внутренней сети
  ingress {
    protocol       = "TCP"
    description    = "Allow NodePort range from internal network"
    v4_cidr_blocks = local.internal_cidrs
    from_port      = 30000
    to_port        = 32767
  }

  # NodePort range - из интернета (для Grafana и других сервисов)
  ingress {
    protocol       = "TCP"
    description    = "Allow NodePort range from internet (Grafana, etc)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 30000
    to_port        = 32767
  }

  # Prometheus - из интернета (через бастион)
  ingress {
    protocol       = "TCP"
    description    = "Allow Prometheus from internet"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 9090
    to_port        = 9090
  }

  # Loki - из интернета (через бастион)
  ingress {
    protocol       = "TCP"
    description    = "Allow Loki from internet"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 3100
    to_port        = 3100
  }

  # kubelet - только из внутренней сети
  ingress {
    protocol       = "TCP"
    description    = "Allow kubelet from internal network"
    v4_cidr_blocks = local.internal_cidrs
    from_port      = 10250
    to_port        = 10250
  }

  # etcd - только из внутренней сети
  ingress {
    protocol       = "TCP"
    description    = "Allow etcd from internal network"
    v4_cidr_blocks = local.internal_cidrs
    from_port      = 2379
    to_port        = 2380
  }

  # HTTP (Ingress) - из интернета (только для Ingress-ноды)
  ingress {
    protocol       = "TCP"
    description    = "Allow HTTP from internet (ingress node)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 80
    to_port        = 80
  }

  # HTTPS - из интернета (только для Ingress-ноды)
  ingress {
    protocol       = "TCP"
    description    = "Allow HTTPS from internet (ingress node)"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 443
    to_port        = 443
  }

  # ICMP - из интернета
  ingress {
    protocol       = "ICMP"
    description    = "Allow ICMP from internet"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }

  # Egress - ICMP
  egress {
    protocol       = "ICMP"
    description    = "Allow ICMP egress"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }

  # Egress - весь остальной трафик
  egress {
    protocol       = "ANY"
    description    = "Allow all TCP/UDP egress"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 0
    to_port        = 65535
  }
}

# ==========================================
# Bastion-нода (публичная подсеть, публичный IP)
# ==========================================

resource "yandex_compute_instance" "bastion" {
  allow_stopping_for_update = true

  name        = "bastion-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = 2
    memory        = 2
    core_fraction = 20
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = 10
      type     = "network-hdd"
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.main.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = false  # Важно: бастион не должен перезапускаться (иначе route table сломается)
  }

  metadata = {
    ssh-keys  = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init-bastion.yaml", {
      hostname                = "bastion-01"
      ssh_user                = var.ssh_user
      ssh_public_key          = file(var.ssh_public_key)
      ssh_private_key_content = file(var.ssh_private_key)
      timezone                = var.timezone
    })
  }
}

# ==========================================
# Master-нода (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "k8s-master" {
  allow_stopping_for_update = true

  count       = var.master_count
  name        = "k8s-master-0${count.index + 1}"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.master_cores
    memory        = var.master_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = false
  }

  metadata = {
    ssh-keys  = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-master-0${count.index + 1}"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Worker 1 = Ingress-нода (публичная подсеть, публичный IP)
# ==========================================

resource "yandex_compute_instance" "k8s-worker-ingress" {
  allow_stopping_for_update = true

  name        = "k8s-worker-ingress-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.worker_cores
    memory        = var.worker_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.main.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = true
  }

  metadata = {
    ssh-keys  = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-worker-ingress-01"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Worker 2+ (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "k8s-worker" {
  allow_stopping_for_update = true

  count       = var.worker_count - 1
  name        = "k8s-worker-0${count.index + 2}"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.worker_cores
    memory        = var.worker_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = true
  }

  metadata = {
    ssh-keys  = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-worker-0${count.index + 2}"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Мониторинг-нода (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "monitoring" {
  allow_stopping_for_update = true

  name        = "monitoring-node-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = 4
    memory        = 8
    core_fraction = 100
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = 25
      type     = "network-ssd"
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = false
  }

  metadata = {
    ssh-keys  = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "monitoring-node-01"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Container Registry
# ==========================================

resource "yandex_container_registry" "main" {
  name      = var.registry_name
  folder_id = var.folder_id
}
