output "private_subnet_cidrs" {
  value = [for az in local.azs : local.subnets[az]]
}
