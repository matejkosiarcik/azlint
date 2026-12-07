target "default" {
  targets = ["build"]
}

target "build" {
  context    = "."
  dockerfile = "Dockerfile"
  tags       = ["matejkosiarcik/azlint:dev"]
}

target "build-multiplatform" {
  matrix = {
    arch = ["amd64", "arm64"]
  }

  name       = "build-${arch}"
  context    = "."
  dockerfile = "Dockerfile"
  platforms  = ["linux/${arch}"]
  tags       = ["matejkosiarcik/azlint:dev-${arch}"]
}
