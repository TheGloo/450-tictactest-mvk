variable "environment" {
  description = "name of the environment, part of names and tags"
  type        = string

  validation {
    condition     = contains(["staging", "prod"], var.environment)
    error_message = "environment must be staging or prod (dev runs locally)."
  }
}

variable "region" {
  description = "AWS region (the Learner Lab only allows us-east-1 and us-west-2)"
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "EC2 instance type; t3.micro has 1 GB RAM, one JVM per player needs about 60 MB"
  type        = string
  default     = "t3.micro"
}

variable "max_players" {
  description = "simultaneous games, every game is its own JVM"
  type        = number
  default     = 10
}

variable "protect" {
  description = "instance, Elastic IP and buckets cannot be destroyed (prevent_destroy, termination protection)"
  type        = bool
  default     = false
}

variable "frontend_versioning" {
  description = "keep old versions of the frontend files: an overwritten or deleted file can be restored"
  type        = bool
  default     = false
}

variable "show_environment" {
  description = "the frontend shows the name of the environment as a banner (config.js)"
  type        = bool
  default     = false
}
