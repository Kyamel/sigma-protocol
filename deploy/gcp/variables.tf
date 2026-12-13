# Preencha em terraform.tfvars (veja terraform.tfvars.example).

variable "project" {
  type        = string
  description = "ID do projeto no Google Cloud (não o número)."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "Região. Para e2-micro gratuito use us-west1, us-central1 ou us-east1."
}

variable "zone" {
  type        = string
  default     = "us-central1-a"
  description = "Zona dentro da região."
}

variable "machine_type" {
  type        = string
  default     = "e2-micro"
  description = "Tipo da VM. e2-micro é Always Free nas regiões us-west1/us-central1/us-east1."
}

variable "image" {
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2204-lts"
  description = "Imagem do boot disk (família)."
}

variable "ssh_user" {
  type        = string
  default     = "sigma"
  description = "Usuário Linux criado na VM para acesso SSH (par da chave pública)."
}

variable "ssh_public_key" {
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
  description = "Chave SSH pública instalada na VM (o par privado é usado por deploy.sh)."
}

variable "udp_port" {
  type        = number
  default     = 9000
  description = "Porta UDP do servidor Sigma."
}

variable "dashboard_port" {
  type        = number
  default     = 8080
  description = "Porta TCP do dashboard web."
}

variable "client_cidr" {
  type        = string
  default     = "0.0.0.0/0"
  description = "De onde cliente/SSH/dashboard podem acessar. Restrinja ao seu IP (ex.: 203.0.113.4/32) para mais segurança."
}
