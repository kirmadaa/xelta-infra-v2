#!/bin/bash
# Re-acquires the persistent data volume for this single-instance group, then
# hands over to the component script. Runs as root from cloud-init.
set -euo pipefail
exec > >(tee /var/log/node-prelude.log) 2>&1

TOKEN=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')
imds() { curl -sS -H "X-aws-ec2-metadata-token: $TOKEN" "http://169.254.169.254/latest/meta-data/$1"; }

INSTANCE_ID=$(imds instance-id)
REGION="${region}"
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
