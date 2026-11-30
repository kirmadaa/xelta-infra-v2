# Single Valkey node on the k3s server (dev and prep). Data lives on the server's
# persistent volume (/var/lib/rancher), so it survives instance replacement.
# Reached from ECS through the server's private IP on hostPort 6379
# (redis-rw.<zone>), and from pods through the valkey.data Service.
apiVersion: v1
kind: Namespace
metadata:
  name: data
  labels:
    # Valkey needs a hostPort (ECS reaches it on the server IP), a hostPath volume and a
    # root init container; the cluster default is the restricted level, which refuses all three.
    pod-security.kubernetes.io/enforce: privileged
---
apiVersion: v1
kind: Service
metadata:
  name: valkey
  namespace: data
spec:
  selector:
    app: valkey
  ports:
    - name: redis
      port: 6379
      targetPort: 6379
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: valkey
  namespace: data
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: valkey
  template:
    metadata:
      labels:
        app: valkey
    spec:
      nodeSelector:
        node-role.platform/server: "true"
      terminationGracePeriodSeconds: 30
      initContainers:
        - name: data-perms
          image: ${image}
          command: ["sh", "-c", "mkdir -p /data && chown -R 999:999 /data"]
          securityContext:
            runAsUser: 0
          volumeMounts:
            - name: data
              mountPath: /data
      containers:
        - name: valkey
          image: ${image}
          command: ["valkey-server"]
          args:
            - "--requirepass"
            - "$(VALKEY_PASSWORD)"
            - "--appendonly"
            - "yes"
            - "--dir"
            - "/data"
            - "--save"
            - "60 1000"
            - "--maxmemory"
            - "${maxmemory}"
            - "--maxmemory-policy"
            - "noeviction"
          env:
            - name: VALKEY_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: valkey-auth
                  key: password
          ports:
            - name: redis
              containerPort: 6379
              hostPort: 6379
          readinessProbe:
            tcpSocket:
              port: 6379
            periodSeconds: 5
          livenessProbe:
            exec:
              command: ["sh", "-c", "valkey-cli --no-auth-warning -a \"$VALKEY_PASSWORD\" ping | grep -q PONG"]
            initialDelaySeconds: 10
            periodSeconds: 10
            timeoutSeconds: 3
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 1536Mi
          securityContext:
            runAsUser: 999
            runAsNonRoot: true
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data
          hostPath:
            path: /var/lib/rancher/valkey
            type: DirectoryOrCreate
