variable "prefix" { type = string }

resource "aws_ecr_repository" "app" {
  name                 = "${var.prefix}/pitches-app"
  image_tag_mutability = "IMMUTABLE" # tags = git SHA, never overwritten
  force_delete         = true

  image_scanning_configuration { scan_on_push = true }

  encryption_configuration { encryption_type = "AES256" }
}

# Keep the last 15 images (enough history to roll back), saves storage cost
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep last 15 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 15 }
      action       = { type = "expire" }
    }]
  })
}

output "repository_url" { value = aws_ecr_repository.app.repository_url }
output "registry_host" { value = split("/", aws_ecr_repository.app.repository_url)[0] }
