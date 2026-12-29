{{/*
Chart name, optionally overridden by nameOverride.
*/}}
{{- define "akto-central-setup.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified release name. Every resource in this chart is named
"<fullname>-<component>" so the release name alone is enough to find anything.
*/}}
{{- define "akto-central-setup.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "akto-central-setup.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Name of a single component's resources, e.g. "akto-central-setup-dashboard".
Usage: {{ include "akto-central-setup.componentName" (list . "dashboard") }}
*/}}
{{- define "akto-central-setup.componentName" -}}
{{- $ctx := index . 0 -}}
{{- $component := index . 1 -}}
{{- printf "%s-%s" (include "akto-central-setup.fullname" $ctx) $component | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Labels shared by every object in the chart.
*/}}
{{- define "akto-central-setup.labels" -}}
helm.sh/chart: {{ include "akto-central-setup.chart" . }}
{{ include "akto-central-setup.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: akto
{{- end }}

{{- define "akto-central-setup.selectorLabels" -}}
app.kubernetes.io/name: {{ include "akto-central-setup.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Per-component label sets.
Usage: {{ include "akto-central-setup.componentLabels" (list . "dashboard") }}
*/}}
{{- define "akto-central-setup.componentLabels" -}}
{{- $ctx := index . 0 -}}
{{- $component := index . 1 -}}
{{ include "akto-central-setup.labels" $ctx }}
app.kubernetes.io/component: {{ $component }}
{{- end }}

{{- define "akto-central-setup.componentSelectorLabels" -}}
{{- $ctx := index . 0 -}}
{{- $component := index . 1 -}}
{{ include "akto-central-setup.selectorLabels" $ctx }}
app.kubernetes.io/component: {{ $component }}
{{- end }}

{{- define "akto-central-setup.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "akto-central-setup.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
------------------------------------------------------------------------------
How containers receive secrets (global.secrets.mode).

  env   NAME comes from a secretKeyRef.
  file  the key is mounted under /etc/akto/secrets and only its path is passed,
        as NAME_FILE. For clusters whose policy rejects secrets in env vars.
------------------------------------------------------------------------------
*/}}
{{- define "akto-central-setup.secrets.fileMode" -}}
{{- /* Values kept by "helm upgrade --reuse-values" from an older chart have no global.secrets. */ -}}
{{- $mode := (.Values.global.secrets).mode | default "env" -}}
{{- if eq $mode "file" -}}
true
{{- else if ne $mode "env" -}}
{{- fail (printf "global.secrets.mode must be env or file, got %q" $mode) -}}
{{- end -}}
{{- end }}

{{- define "akto-central-setup.secrets.path" -}}
{{- printf "/etc/akto/secrets/%s" . -}}
{{- end }}

{{/*
One secret env var. Append true for a key that may be missing.
Usage: {{ include "akto-central-setup.secrets.env" (list $ctx "NAME" "key") }}
*/}}
{{- define "akto-central-setup.secrets.env" -}}
{{- $ctx := index . 0 -}}
{{- $name := index . 1 -}}
{{- $key := index . 2 -}}
{{- if include "akto-central-setup.secrets.fileMode" $ctx -}}
- name: {{ $name }}_FILE
  value: {{ include "akto-central-setup.secrets.path" $key | quote }}
{{- else -}}
- name: {{ $name }}
  valueFrom:
    secretKeyRef:
      name: {{ $ctx.Values.global.keyVault.secretName }}
      key: {{ $key }}
      {{- if gt (len .) 3 }}
      optional: true
      {{- end }}
{{- end }}
{{- end }}

{{- define "akto-central-setup.secrets.volumeMount" -}}
{{- if include "akto-central-setup.secrets.fileMode" . -}}
- name: akto-secrets
  mountPath: /etc/akto/secrets
  readOnly: true
{{- end }}
{{- end }}

{{/*
Only the keys one component reads. A missing required key keeps the pod from
starting, as a missing secretKeyRef does; a missing optional key is skipped.
Usage: {{ include "akto-central-setup.secrets.volume" (list $ctx $requiredKeys $optionalKeys) }}
*/}}
{{- define "akto-central-setup.secrets.volume" -}}
{{- $ctx := index . 0 -}}
{{- $required := index . 1 | uniq -}}
{{- $optional := index . 2 | uniq -}}
{{- if include "akto-central-setup.secrets.fileMode" $ctx -}}
- name: akto-secrets
  projected:
    sources:
    {{- with $required }}
    - secret:
        name: {{ $ctx.Values.global.keyVault.secretName }}
        items:
        {{- range . }}
        - key: {{ . }}
          path: {{ . }}
        {{- end }}
    {{- end }}
    {{- with $optional }}
    - secret:
        name: {{ $ctx.Values.global.keyVault.secretName }}
        optional: true
        items:
        {{- range . }}
        - key: {{ . }}
          path: {{ . }}
        {{- end }}
    {{- end }}
{{- end }}
{{- end }}

{{/*
------------------------------------------------------------------------------
Shared env blocks. These exist so Mongo/Elasticsearch wiring is written once
and consumed identically by every component - the old charts each had their
own copy, which is how they drifted apart.
------------------------------------------------------------------------------
*/}}

{{/*
AKTO_MONGO_CONN, always sourced from Key Vault. global.mongo.x509 only gates
a fail-fast check here - the actual x509 connection-string parameters
("authMechanism=MONGODB-X509&tls=true") have to be part of the value you sync
into Key Vault, since the chart never sees the plaintext string to rewrite it.
*/}}
{{- define "akto-central-setup.mongoEnv" -}}
{{- if and .Values.global.mongo.x509 (not .Values.global.tls.enabled) }}
{{- fail "global.mongo.x509=true requires global.tls.enabled=true - the client certificate has to be mounted for MONGODB-X509 to work" }}
{{- end }}
{{ include "akto-central-setup.secrets.env" (list . "AKTO_MONGO_CONN" (include "akto-central-setup.mongoSecretKey" .)) }}
{{- with .Values.global.mongo.dbNamePrefix }}
- name: AKTO_DB_NAME_PREFIX
  value: {{ quote . }}
{{- end }}
{{- end }}

{{- define "akto-central-setup.mongoSecretKey" -}}
{{- .Values.global.mongo.secretKey | default "aktoMongoConn" -}}
{{- end }}

{{- define "akto-central-setup.elasticsearch.hostKey" -}}
{{- .Values.global.elasticsearch.esHostSecretKey | default "esHost" -}}
{{- end }}

{{- define "akto-central-setup.elasticsearch.apiKeyKey" -}}
{{- .Values.global.elasticsearch.esApiKeySecretKey | default "esApiKey" -}}
{{- end }}

{{/*
Elasticsearch env. Emitted by dashboard and database-abstractor, which are the
only two processes that talk to ES. ES_HOST/ES_API_KEY always come from Key
Vault - sync an empty string for esHost to disable ES-backed features.
*/}}
{{- define "akto-central-setup.elasticsearchEnv" -}}
- name: SEARCH_BACKEND
  value: {{ quote .Values.global.elasticsearch.searchBackend }}
- name: ES_INDEX_AGENT_QUERY
  value: {{ .Values.global.elasticsearch.indexAgentQuery | default "agent_query_logs" | quote }}
{{- if .Values.elasticsearch.enabled }}
# Elasticsearch is deployed by this chart, so its address is known here - no
# reason to make an operator sync a value the chart can compute (same as every
# other cross-service URL in this chart). Only the API key still comes from Key
# Vault, since only a human can mint it (see the chart README).
- name: ES_HOST
  value: {{ include "akto-central-setup.elasticsearch.url" . | quote }}
{{- else }}
{{ include "akto-central-setup.secrets.env" (list . "ES_HOST" (include "akto-central-setup.elasticsearch.hostKey" .) true) }}
{{- end }}
{{ include "akto-central-setup.secrets.env" (list . "ES_API_KEY" (include "akto-central-setup.elasticsearch.apiKeyKey" .) true) }}
{{- end }}

{{/*
Env shared by every Akto JVM component.
*/}}
{{- define "akto-central-setup.commonEnv" -}}
- name: IS_KUBERNETES
  value: "true"
- name: AKTO_ACCOUNT_NAME
  value: {{ quote .Values.global.accountName }}
- name: AKTO_CONFIG_NAME
  value: {{ quote .Values.global.configName }}
- name: KUBERNETES_CLUSTER_DOMAIN
  value: {{ quote .Values.global.kubernetesClusterDomain }}
{{- end }}

{{/*
------------------------------------------------------------------------------
Certificate-based auth (x509 / mutual TLS) to Mongo and Elasticsearch.

The Mongo Java driver and the OkHttp client the Elasticsearch code uses both
read TLS material from the JVM's default SSLContext, so pointing the standard
javax.net.ssl.* system properties at a mounted keystore is enough to get client
certificates presented on both connections. Nothing in the application changes.
------------------------------------------------------------------------------
*/}}

{{- define "akto-central-setup.tls.enabled" -}}
{{- if .Values.global.tls.enabled -}}
true
{{- end -}}
{{- end }}

{{/*
Absolute paths of the stores the JVM will load. For the pem format the init
container writes them into an emptyDir at the same mount path.
*/}}
{{- define "akto-central-setup.tls.keystorePath" -}}
{{- $t := .Values.global.tls -}}
{{- if eq $t.format "pem" -}}
{{- printf "%s/keystore.p12" $t.mountPath -}}
{{- else -}}
{{- printf "%s/%s" $t.mountPath $t.keystoreKey -}}
{{- end -}}
{{- end }}

{{- define "akto-central-setup.tls.truststorePath" -}}
{{- $t := .Values.global.tls -}}
{{- if eq $t.format "pem" -}}
{{- printf "%s/truststore.p12" $t.mountPath -}}
{{- else -}}
{{- printf "%s/%s" $t.mountPath $t.truststoreKey -}}
{{- end -}}
{{- end }}

{{- define "akto-central-setup.tls.storeType" -}}
{{- if eq .Values.global.tls.format "jks" -}}
JKS
{{- else -}}
PKCS12
{{- end -}}
{{- end }}

{{- define "akto-central-setup.tls.keystorePasswordKey" -}}
{{- .Values.global.tls.keystorePasswordKey | default "tlsKeystorePassword" -}}
{{- end }}

{{- define "akto-central-setup.tls.truststorePasswordKey" -}}
{{- .Values.global.tls.truststorePasswordKey | default "tlsTruststorePassword" -}}
{{- end }}

{{/*
Password env vars, always sourced from Key Vault - kept as their own
variables so the JVM options string can interpolate them with $(VAR) instead
of embedding the secret in the manifest.
*/}}
{{- define "akto-central-setup.tls.passwordEnv" -}}
{{ include "akto-central-setup.secrets.env" (list . "AKTO_TLS_KEYSTORE_PASSWORD" (include "akto-central-setup.tls.keystorePasswordKey" .)) }}
{{ include "akto-central-setup.secrets.env" (list . "AKTO_TLS_TRUSTSTORE_PASSWORD" (include "akto-central-setup.tls.truststorePasswordKey" .)) }}
{{- end }}

{{/*
The JVM options that activate the stores, one per line. The two password options
are passed in whole, since each mode supplies them differently.
*/}}
{{- define "akto-central-setup.tls.jvmOpts" -}}
{{- $ctx := index . 0 -}}
-Djavax.net.ssl.keyStore={{ include "akto-central-setup.tls.keystorePath" $ctx }}
-Djavax.net.ssl.keyStoreType={{ include "akto-central-setup.tls.storeType" $ctx }}
{{ index . 1 }}
-Djavax.net.ssl.trustStore={{ include "akto-central-setup.tls.truststorePath" $ctx }}
-Djavax.net.ssl.trustStoreType={{ include "akto-central-setup.tls.storeType" $ctx }}
{{ index . 2 }}
{{- end }}

{{/*
Full TLS env block: passwords plus the JVM options that activate them.

In file mode the init container writes the options, passwords included, to a
java @argfile. Only JDK_JAVA_OPTIONS can load one, so javaOptsEnvVar does not
apply there.
*/}}
{{- define "akto-central-setup.tls.env" -}}
{{- if include "akto-central-setup.tls.enabled" . }}
{{- $t := .Values.global.tls }}
{{- if include "akto-central-setup.secrets.fileMode" . }}
- name: JDK_JAVA_OPTIONS
  value: "@/etc/akto/tls-jvm/options{{ with $t.extraJavaOpts }} {{ . }}{{ end }}"
{{- else }}
{{- include "akto-central-setup.tls.passwordEnv" . }}
- name: {{ $t.javaOptsEnvVar }}
  value: >-
    {{- include "akto-central-setup.tls.jvmOpts" (list . "-Djavax.net.ssl.keyStorePassword=$(AKTO_TLS_KEYSTORE_PASSWORD)" "-Djavax.net.ssl.trustStorePassword=$(AKTO_TLS_TRUSTSTORE_PASSWORD)") | nindent 4 }}
    {{- with $t.extraJavaOpts }} {{ . }}{{ end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Init container that turns PEM material into a PKCS12 keystore and truststore.
Rendered for format: pem, and for every format in file mode, where it also
writes the JVM options file that carries the store passwords.
*/}}
{{- define "akto-central-setup.tls.initContainers" -}}
{{- $t := .Values.global.tls }}
{{- $pem := eq $t.format "pem" }}
{{- $fileMode := include "akto-central-setup.secrets.fileMode" . }}
{{- if and (include "akto-central-setup.tls.enabled" .) (or $pem $fileMode) }}
- name: tls-cert-converter
  image: "{{ $t.pem.image.repository }}:{{ $t.pem.image.tag }}"
  imagePullPolicy: {{ $t.pem.image.pullPolicy }}
  command: ["/bin/sh", "-c"]
  args:
    - |
      set -e
      {{- if $fileMode }}
      AKTO_TLS_KEYSTORE_PASSWORD="$(cat "$AKTO_TLS_KEYSTORE_PASSWORD_FILE")"
      AKTO_TLS_TRUSTSTORE_PASSWORD="$(cat "$AKTO_TLS_TRUSTSTORE_PASSWORD_FILE")"

      # java @argfile: one quoted option per line, with \ and " escaped.
      escape() { printf '%s' "$1" | sed 's/[\\"]/\\&/g'; }
      cat > /etc/akto/tls-jvm/options <<EOF
      {{- include "akto-central-setup.tls.jvmOpts" (list . `"-Djavax.net.ssl.keyStorePassword=$(escape "$AKTO_TLS_KEYSTORE_PASSWORD")"` `"-Djavax.net.ssl.trustStorePassword=$(escape "$AKTO_TLS_TRUSTSTORE_PASSWORD")"`) | nindent 6 }}
      EOF
      chmod {{ $t.storeFileMode }} /etc/akto/tls-jvm/options
      {{- end }}
      {{- if $pem }}
      echo "Building PKCS12 stores from PEM material..."

      # Client keystore: certificate + private key.
      openssl pkcs12 -export \
        -in /tls-pem/{{ $t.pem.certKey }} \
        -inkey /tls-pem/{{ $t.pem.keyKey }} \
        -name akto-client \
        -out {{ $t.mountPath }}/keystore.p12 \
        -passout pass:"$AKTO_TLS_KEYSTORE_PASSWORD"

      {{- if $t.includeSystemCAs }}
      # Start from the JDK's CA bundle so publicly-signed endpoints keep
      # working, then add the private CA to it.
      SYS_CACERTS="$JAVA_HOME/lib/security/cacerts"
      cp "$SYS_CACERTS" {{ $t.mountPath }}/truststore.p12
      keytool -storepasswd -noprompt \
        -keystore {{ $t.mountPath }}/truststore.p12 \
        -storepass changeit \
        -new "$AKTO_TLS_TRUSTSTORE_PASSWORD" 2>/dev/null || true
      {{- end }}

      {{- if $t.pem.caKey }}
      keytool -importcert -noprompt \
        -alias akto-db-ca \
        -file /tls-pem/{{ $t.pem.caKey }} \
        -keystore {{ $t.mountPath }}/truststore.p12 \
        -storetype PKCS12 \
        -storepass "$AKTO_TLS_TRUSTSTORE_PASSWORD"
      {{- end }}

      # This container runs as root but the application containers do not
      # (the Akto images run as an unprivileged user). openssl creates the
      # keystore 0600/root, which the app then cannot read - and the JVM
      # reports that as "Unable to create default SSLContext" rather than a
      # permission error. Widen it to match how Kubernetes mounts Secret
      # volumes; the file never leaves this pod's emptyDir.
      chmod {{ $t.storeFileMode }} {{ $t.mountPath }}/keystore.p12 {{ $t.mountPath }}/truststore.p12

      echo "Wrote keystore.p12 and truststore.p12 to {{ $t.mountPath }}"
      ls -l {{ $t.mountPath }}
      {{- end }}
  env:
    {{- include "akto-central-setup.tls.passwordEnv" . | nindent 4 }}
  volumeMounts:
  {{- if $pem }}
  - name: tls-pem
    mountPath: /tls-pem
    readOnly: true
  - name: tls-stores
    mountPath: {{ $t.mountPath }}
  {{- end }}
  {{- if $fileMode }}
  {{- include "akto-central-setup.secrets.volumeMount" . | nindent 2 }}
  - name: tls-jvm
    mountPath: /etc/akto/tls-jvm
  {{- end }}
{{- end }}
{{- end }}

{{/*
------------------------------------------------------------------------------
Volumes. One place emits both the Key Vault CSI volume and the TLS material, so
component templates never have to reason about which combination is active.
------------------------------------------------------------------------------
*/}}
{{- define "akto-central-setup.volumeMounts" -}}
- name: secrets-store
  mountPath: /mnt/secrets-store
  readOnly: true
{{- if include "akto-central-setup.tls.enabled" . }}
- name: tls-stores
  mountPath: {{ .Values.global.tls.mountPath }}
  readOnly: {{ ne .Values.global.tls.format "pem" }}
{{- end }}
{{- if include "akto-central-setup.secrets.fileMode" . }}
{{ include "akto-central-setup.secrets.volumeMount" . }}
{{- if include "akto-central-setup.tls.enabled" . }}
- name: tls-jvm
  mountPath: /etc/akto/tls-jvm
  readOnly: true
{{- end }}
{{- end }}
{{- end }}

{{- define "akto-central-setup.volumes" -}}
- name: secrets-store
  csi:
    driver: secrets-store.csi.k8s.io
    readOnly: true
    volumeAttributes:
      secretProviderClass: {{ .Values.global.keyVault.secretProviderClass }}
{{- if include "akto-central-setup.tls.enabled" . }}
{{- $t := .Values.global.tls }}
{{- if eq $t.format "pem" }}
# Raw PEM from the Secret, plus a scratch dir the init container writes the
# converted Java stores into.
- name: tls-pem
  secret:
    secretName: {{ $t.secretName }}
- name: tls-stores
  emptyDir: {}
{{- else }}
- name: tls-stores
  secret:
    secretName: {{ $t.secretName }}
{{- end }}
{{- if include "akto-central-setup.secrets.fileMode" . }}
# In memory: it holds the store passwords.
- name: tls-jvm
  emptyDir:
    medium: Memory
{{- end }}
{{- end }}
{{- end }}

{{/*
Secret files for the Akto JVM components. $es: whether the component also uses
elasticsearchEnv.
Usage: {{ include "akto-central-setup.jvmSecretVolume" (list $ctx $es) }}
*/}}
{{- define "akto-central-setup.jvmSecretVolume" -}}
{{- $ctx := index . 0 -}}
{{- $required := list (include "akto-central-setup.mongoSecretKey" $ctx) -}}
{{- if include "akto-central-setup.tls.enabled" $ctx -}}
{{- $required = concat $required (list (include "akto-central-setup.tls.keystorePasswordKey" $ctx) (include "akto-central-setup.tls.truststorePasswordKey" $ctx)) -}}
{{- end -}}
{{- $optional := list -}}
{{- if index . 1 -}}
{{- $optional = append $optional (include "akto-central-setup.elasticsearch.apiKeyKey" $ctx) -}}
{{- if not $ctx.Values.elasticsearch.enabled -}}
{{- $optional = append $optional (include "akto-central-setup.elasticsearch.hostKey" $ctx) -}}
{{- end -}}
{{- end -}}
{{- include "akto-central-setup.secrets.volume" (list $ctx $required $optional) -}}
{{- end }}

{{/*
------------------------------------------------------------------------------
Database-abstractor write-scaling pipeline (Kafka producer/consumer split).
------------------------------------------------------------------------------
*/}}

{{/*
Kafka broker Service address for the write pipeline.
*/}}
{{- define "akto-central-setup.writePipeline.kafkaBrokerUrl" -}}
{{- printf "%s:9092" (include "akto-central-setup.componentName" (list . "database-abstractor-kafka")) -}}
{{- end }}

{{/*
Env shared by every write-pipeline pod - deliberately everything commonEnv
sets EXCEPT IS_KUBERNETES. See the comment on databaseAbstractor.writePipeline
in values.yaml for why: the app's Kafka client hardcodes the broker address to
a same-pod sidecar whenever IS_KUBERNETES=true, which breaks a standalone
broker shared across producer + consumer pods.
*/}}
{{- define "akto-central-setup.writePipeline.commonEnv" -}}
- name: AKTO_ACCOUNT_NAME
  value: {{ quote .Values.global.accountName }}
- name: AKTO_CONFIG_NAME
  value: {{ quote .Values.global.configName }}
- name: KUBERNETES_CLUSTER_DOMAIN
  value: {{ quote .Values.global.kubernetesClusterDomain }}
{{- end }}

{{/*
------------------------------------------------------------------------------
Service URLs. These are what remove the manual --set commands: any component
that needs to reach another one resolves it from here instead of the operator
pasting an FQDN.
------------------------------------------------------------------------------
*/}}

{{- define "akto-central-setup.threatBackend.url" -}}
{{- printf "http://%s.%s.svc.%s:%v" (include "akto-central-setup.componentName" (list . "threat-backend")) .Release.Namespace .Values.global.kubernetesClusterDomain .Values.threatBackend.service.httpPort -}}
{{- end }}

{{- define "akto-central-setup.databaseAbstractor.url" -}}
{{- printf "http://%s.%s.svc.%s:%v" (include "akto-central-setup.componentName" (list . "database-abstractor")) .Release.Namespace .Values.global.kubernetesClusterDomain .Values.databaseAbstractor.service.port -}}
{{- end }}

{{/*
Threat backend URL the dashboard should call. An explicit override wins;
otherwise it points at the in-chart threat backend when that is enabled, and
finally falls back to Akto SaaS.
*/}}
{{- define "akto-central-setup.dashboard.threatBackendUrl" -}}
{{- if .Values.dashboard.env.threatDetectionBackendUrl -}}
{{- .Values.dashboard.env.threatDetectionBackendUrl -}}
{{- else if .Values.threatBackend.enabled -}}
{{- include "akto-central-setup.threatBackend.url" . -}}
{{- else -}}
https://tbs.akto.io
{{- end -}}
{{- end }}

{{/*
------------------------------------------------------------------------------
Self-hosted Elasticsearch / Kibana (optional, see values.yaml).
------------------------------------------------------------------------------
*/}}

{{/*
In-cluster Elasticsearch address. Plain http on purpose: this endpoint never
leaves the cluster, and turning on Elasticsearch's HTTP TLS would put a
self-signed CA in the path of the JVM's ONE truststore - the same truststore
this chart already builds for Mongo mTLS. Authentication is still enforced
(API key, see global.elasticsearch.esApiKeySecretKey); it is transport
encryption that is deliberately left off here.
*/}}
{{- define "akto-central-setup.elasticsearch.url" -}}
{{- printf "http://%s.%s.svc.%s:%v" (include "akto-central-setup.componentName" (list . "elasticsearch")) .Release.Namespace .Values.global.kubernetesClusterDomain .Values.elasticsearch.service.port -}}
{{- end }}

{{/*
Key Vault CSI volume only - for pods that need a synced secret but none of the
Mongo/ES TLS stores (Elasticsearch and Kibana are not JVM Akto services).
*/}}
{{- define "akto-central-setup.keyVault.volumeMounts" -}}
- name: secrets-store
  mountPath: /mnt/secrets-store
  readOnly: true
{{- end }}

{{- define "akto-central-setup.keyVault.volumes" -}}
- name: secrets-store
  csi:
    driver: secrets-store.csi.k8s.io
    readOnly: true
    volumeAttributes:
      secretProviderClass: {{ .Values.global.keyVault.secretProviderClass }}
{{- end }}

{{/*
Scheduling block shared by the components that don't spell it out themselves.
*/}}
{{- define "akto-central-setup.scheduling" -}}
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}
