# Runbook: Reach the k3s cluster

There is no SSH and no public address. Operators enter through the **jump host**, one per peered group: production has one in ap-south-1 that also reaches eu-north-1 and us-east-2 (and prep) over VPC peering, and dev has its own because its VPC is not peered. It is a small private instance reachable only through AWS Systems Manager. Access is controlled by IAM and every session is recorded by Systems Manager.

You need: the AWS CLI with the Session Manager plugin, and IAM permission for `ssm:StartSession` on the jump host.

## kubectl from your laptop

```bash
region=ap-south-1; env=prod; short=aps1      # where the jump host lives
target_region=eu-north-1                       # region of the cluster you want
jump=$(aws ec2 describe-instances --region $region --filters Name=tag:Name,Values=xelta-$env-$short-jump Name=instance-state-name,Values=running --query "Reservations[0].Instances[0].InstanceId" --output text)
server_ip=$(aws ssm get-parameter --region $region --name /platform/tf/$env/$target_region/k3s/server_ip --query Parameter.Value --output text)

aws ssm start-session --region $region --target "$jump" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "host=$server_ip,portNumber=6443,localPortNumber=6443"
```

In a second terminal, use a kubeconfig whose server is `https://127.0.0.1:6443` with `tls-server-name: kubernetes` (the API certificate does not list 127.0.0.1 unless the `tls-san` setting adds it). The kubeconfig itself is on the server at `/etc/rancher/k3s/k3s.yaml`; fetch it with a shell session on the server (below), never by copying it into a repository.

## A shell on the jump host or the server

```bash
aws ssm start-session --region $region --target "$jump"          # jump host
aws ssm start-session --region $region --target <k3s-server-id>  # server, same permission model
```

## Notes

- If ap-south-1 is down, the hub jump host is down too. Break glass: `aws ssm start-session --target <k3s-server-instance-id>` works directly because the servers have the Systems Manager role.
- The jump host replaces nothing in the cluster: the k3s API stays closed to everything except the jump host, the agents and the hub.
- Stop sessions you are not using; there is no idle limit unless you set one in the Session Manager preferences.
- If the jump host is unhealthy, replace it with `terraform apply -replace=module.jump_host.aws_instance.this` in the `k3s` root.
