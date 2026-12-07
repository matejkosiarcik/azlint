target "default" {
  targets = ["build"]
}

target "build" {
  context    = "."
  dockerfile = "Dockerfile"
  tags       = ["matejkosiarcik/azlint:dev"]
}
