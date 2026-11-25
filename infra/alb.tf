# Application Load Balancer with blue/green target groups.
#
# The app host runs one container per colour (blue :8081, green :8082).
# The listener forwards to exactly one colour. Jenkins starts the new
# version in the idle colour, waits until the ALB sees it healthy, then
# flips the listener. Old containers keep serving until the flip, so
# there is no downtime.

resource "aws_lb" "app" {
  name               = "${local.name}-alb"
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id
}

resource "aws_lb_target_group" "app" {
  for_each = local.colors

  name                 = "${local.name}-${each.key}"
  port                 = each.value
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  target_type          = "instance"
  deregistration_delay = 15

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_target_group_attachment" "app" {
  for_each = local.colors

  target_group_arn = aws_lb_target_group.app[each.key].arn
  target_id        = aws_instance.app.id
  port             = each.value
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app["blue"].arn
  }

  # Jenkins flips this between blue and green on every deploy;
  # Terraform must not flip it back.
  lifecycle {
    ignore_changes = [default_action]
  }
}
