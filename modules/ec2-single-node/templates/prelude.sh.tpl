#!/bin/bash
# Re-acquires the persistent data volume for this single-instance group, then
# hands over to the component script. Runs as root from cloud-init.
set -euo pipefail
exec > >(tee /var/log/node-prelude.log) 2>&1

TOKEN=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')
imds() { curl -sS -H "X-aws-ec2-metadata-token: $TOKEN" "http://169.254.169.254/latest/meta-data/$1"; }

INSTANCE_ID=$(imds instance-id)
REGION="${region}"
FIXED_IP="${fixed_ip}"

# ---- fixed private IP ------------------------------------------------------
# Claim the address on this instance's primary interface (taking it over from the
# previous instance if it is still registered there) and keep it across reboots.
MAC=$(imds mac)
ENI_ID=$(imds "network/interfaces/macs/$MAC/interface-id")
aws ec2 assign-private-ip-addresses --region "$REGION" --network-interface-id "$ENI_ID" \
  --private-ip-addresses "$FIXED_IP" --allow-reassignment

cat > /usr/local/sbin/fixed-ip.sh <<SCRIPT
#!/bin/bash
DEV=\$(ip -o -4 route show to default | awk '{print \$5}' | head -1)
ip -4 addr show dev "\$DEV" | grep -q "$FIXED_IP/" || ip addr add "$FIXED_IP/32" dev "\$DEV"
SCRIPT
chmod 755 /usr/local/sbin/fixed-ip.sh
cat > /etc/systemd/system/fixed-ip.service <<UNIT
[Unit]
Description=Configure the fixed private IP on the primary interface
After=network-online.target
Wants=network-online.target
Before=k3s.service k3s-agent.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/fixed-ip.sh

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now fixed-ip.service
for i in $(seq 1 30); do ip -4 addr | grep -q "$FIXED_IP/" && break; sleep 1; done
ip -4 addr | grep -q "$FIXED_IP/" || { echo "fixed IP $FIXED_IP not configured" >&2; exit 1; }
VOLUME_ID="${volume_id}"
MOUNT="${mount_path}"
BY_ID="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_$${VOLUME_ID//-/}"

# The previous instance's volume detaches when it terminates; wait for it.
for i in $(seq 1 60); do
  STATE=$(aws ec2 describe-volumes --region "$REGION" --volume-ids "$VOLUME_ID" \
    --query 'Volumes[0].State' --output text)
  [ "$STATE" = "available" ] && break
  [ "$STATE" = "in-use" ] && \
    [ "$(aws ec2 describe-volumes --region "$REGION" --volume-ids "$VOLUME_ID" \
      --query 'Volumes[0].Attachments[0].InstanceId' --output text)" = "$INSTANCE_ID" ] && break
  sleep 10
done

if [ ! -e "$BY_ID" ]; then
  aws ec2 attach-volume --region "$REGION" --volume-id "$VOLUME_ID" \
    --instance-id "$INSTANCE_ID" --device /dev/sdf >/dev/null
fi
for i in $(seq 1 60); do [ -e "$BY_ID" ] && break; sleep 2; done
[ -e "$BY_ID" ] || { echo "data volume did not appear" >&2; exit 1; }

# Format only a blank volume; an existing filesystem is mounted as-is.
if ! blkid "$BY_ID" >/dev/null 2>&1; then
  mkfs.xfs -L node-data "$BY_ID"
fi
mkdir -p "$MOUNT"
grep -q " $MOUNT " /etc/fstab || echo "$BY_ID $MOUNT xfs defaults,nofail,noatime 0 2" >> /etc/fstab
mount "$MOUNT" || mount -a
chmod 700 "$MOUNT"

# ---- component script ------------------------------------------------------
${component_script}
