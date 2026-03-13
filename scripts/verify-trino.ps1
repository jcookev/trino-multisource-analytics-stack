param(
    [string]$EnvFile = ".env.real"
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

# Docker/Trino CLI may emit non-fatal messages on stderr; rely on LASTEXITCODE checks below.
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

function Get-EnvValue {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $item = Get-Item -Path ("Env:" + $Name) -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return ""
    }

    return [string]$item.Value
}

function Set-IfEmpty {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [AllowEmptyString()]
        [string]$Value = ""
    )

    $current = Get-EnvValue -Name $Name
    if ([string]::IsNullOrWhiteSpace($current) -and -not [string]::IsNullOrWhiteSpace($Value)) {
        Set-Item -Path ("Env:" + $Name) -Value $Value
    }
}

function Quote-Identifier {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    return '"' + $Name.Replace('"', '""') + '"'
}

function Invoke-DockerCompose {
    param(
        [Parameter(Mandatory = $true)]
        [string]$EnvFile,
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,
        [AllowEmptyString()]
        [string]$InputText = "",
        [switch]$Quiet
    )

    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $hasInput = $PSBoundParameters.ContainsKey("InputText")
        $exitCode = 0
        if ($hasInput -and $Quiet) {
            $InputText | docker compose --env-file $EnvFile @Arguments *> $null
            $exitCode = $LASTEXITCODE
        } elseif ($hasInput) {
            $InputText | docker compose --env-file $EnvFile @Arguments | Out-Host
            $exitCode = $LASTEXITCODE
        } elseif ($Quiet) {
            docker compose --env-file $EnvFile @Arguments *> $null
            $exitCode = $LASTEXITCODE
        } else {
            docker compose --env-file $EnvFile @Arguments | Out-Host
            $exitCode = $LASTEXITCODE
        }
        return [int]$exitCode
    }
    finally {
        $ErrorActionPreference = $previousErrorAction
    }
}

if (!(Test-Path -Path $EnvFile)) {
    throw "Missing env file: $EnvFile"
}

Get-Content -Path $EnvFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -eq "" -or $line.StartsWith("#")) { return }

    $parts = $line.Split("=", 2)
    if ($parts.Count -lt 2) { return }

    $key = $parts[0].Trim()
    $value = $parts[1].Trim()
    if (($value.StartsWith('"') -and $value.EndsWith('"')) -or ($value.StartsWith("'") -and $value.EndsWith("'"))) {
        $value = $value.Substring(1, $value.Length - 2)
    }

    Set-Item -Path ("Env:" + $key) -Value $value
}

# Reuse TARGET_* values when TRINO_* values are not set.
Set-IfEmpty -Name "TRINO_MONGO_URI" -Value (Get-EnvValue -Name "TARGET_MONGO_URI")
Set-IfEmpty -Name "TRINO_MONGO_DATABASE" -Value (Get-EnvValue -Name "TARGET_MONGO_DATABASE")
Set-IfEmpty -Name "TRINO_MONGO_COLLECTION" -Value (Get-EnvValue -Name "TARGET_MONGO_COLLECTION")
Set-IfEmpty -Name "TRINO_POSTGRES_JDBC_URL" -Value (Get-EnvValue -Name "TARGET_POSTGRES_JDBC_URL")
Set-IfEmpty -Name "TRINO_POSTGRES_USER" -Value (Get-EnvValue -Name "TARGET_POSTGRES_USER")
Set-IfEmpty -Name "TRINO_POSTGRES_PASSWORD" -Value (Get-EnvValue -Name "TARGET_POSTGRES_PASSWORD")
Set-IfEmpty -Name "TRINO_POSTGRES_TABLE" -Value (Get-EnvValue -Name "TARGET_POSTGRES_TABLE")
Set-IfEmpty -Name "TRINO_S3_REGION" -Value (Get-EnvValue -Name "TARGET_AWS_REGION")
Set-IfEmpty -Name "TRINO_S3_ACCESS_KEY" -Value (Get-EnvValue -Name "TARGET_AWS_ACCESS_KEY_ID")
Set-IfEmpty -Name "TRINO_S3_SECRET_KEY" -Value (Get-EnvValue -Name "TARGET_AWS_SECRET_ACCESS_KEY")
Set-IfEmpty -Name "TRINO_S3_SESSION_TOKEN" -Value (Get-EnvValue -Name "TARGET_AWS_SESSION_TOKEN")
Set-IfEmpty -Name "TRINO_S3_ENDPOINT" -Value (Get-EnvValue -Name "TARGET_S3_ENDPOINT")
Set-IfEmpty -Name "TRINO_S3_PATH_STYLE_ACCESS" -Value (Get-EnvValue -Name "TARGET_S3_PATH_STYLE_ACCESS")
Set-IfEmpty -Name "TRINO_S3_REGION" -Value (Get-EnvValue -Name "AWS_REGION")
Set-IfEmpty -Name "TRINO_S3_ACCESS_KEY" -Value (Get-EnvValue -Name "AWS_ACCESS_KEY_ID")
Set-IfEmpty -Name "TRINO_S3_SECRET_KEY" -Value (Get-EnvValue -Name "AWS_SECRET_ACCESS_KEY")
Set-IfEmpty -Name "TRINO_S3_SESSION_TOKEN" -Value (Get-EnvValue -Name "AWS_SESSION_TOKEN")

$localMongoUser = Get-EnvValue -Name "MONGO_INITDB_ROOT_USERNAME"
$localMongoPassword = Get-EnvValue -Name "MONGO_INITDB_ROOT_PASSWORD"
if (-not [string]::IsNullOrWhiteSpace($localMongoUser) -and -not [string]::IsNullOrWhiteSpace($localMongoPassword)) {
    Set-IfEmpty -Name "TRINO_MONGO_URI" -Value ("mongodb://" + $localMongoUser + ":" + $localMongoPassword + "@mongo:27017/?authSource=admin")
}

$localPostgresDb = Get-EnvValue -Name "POSTGRES_DB"
if ([string]::IsNullOrWhiteSpace($localPostgresDb)) {
    $localPostgresDb = "appdb"
}
Set-IfEmpty -Name "TRINO_POSTGRES_JDBC_URL" -Value ("jdbc:postgresql://postgres:5432/" + $localPostgresDb)
Set-IfEmpty -Name "TRINO_POSTGRES_USER" -Value (Get-EnvValue -Name "POSTGRES_USER")
Set-IfEmpty -Name "TRINO_POSTGRES_PASSWORD" -Value (Get-EnvValue -Name "POSTGRES_PASSWORD")
Set-IfEmpty -Name "TRINO_S3_ACCESS_KEY" -Value (Get-EnvValue -Name "MINIO_ROOT_USER")
Set-IfEmpty -Name "TRINO_S3_SECRET_KEY" -Value (Get-EnvValue -Name "MINIO_ROOT_PASSWORD")

# Local defaults
Set-IfEmpty -Name "TRINO_MONGO_URI" -Value "mongodb://root:rootpass@mongo:27017/?authSource=admin"
Set-IfEmpty -Name "TRINO_MONGO_DATABASE" -Value "mydb"
Set-IfEmpty -Name "TRINO_MONGO_COLLECTION" -Value "events"
Set-IfEmpty -Name "TRINO_POSTGRES_JDBC_URL" -Value "jdbc:postgresql://postgres:5432/appdb"
Set-IfEmpty -Name "TRINO_POSTGRES_USER" -Value "pguser"
Set-IfEmpty -Name "TRINO_POSTGRES_PASSWORD" -Value "pgpass"
Set-IfEmpty -Name "TRINO_POSTGRES_SCHEMA" -Value "public"
Set-IfEmpty -Name "TRINO_POSTGRES_TABLE" -Value "users"
Set-IfEmpty -Name "TRINO_HIVE_SCHEMA" -Value "integration"
Set-IfEmpty -Name "TRINO_S3_ACCESS_KEY" -Value "minioadmin"
Set-IfEmpty -Name "TRINO_S3_SECRET_KEY" -Value "minioadmin"

$s3Output = Get-EnvValue -Name "TARGET_S3_OUTPUT_PATH"
if ([string]::IsNullOrWhiteSpace((Get-EnvValue -Name "TRINO_HIVE_SCHEMA_LOCATION")) -and -not [string]::IsNullOrWhiteSpace($s3Output)) {
    $trimmed = $s3Output.TrimEnd("/") -replace "^s3a://", "s3://"
    Set-Item -Path "Env:TRINO_HIVE_SCHEMA_LOCATION" -Value ($trimmed + "/trino_hive/")
}
Set-IfEmpty -Name "TRINO_HIVE_SCHEMA_LOCATION" -Value "s3://demo-bucket/trino_hive/"

$region = Get-EnvValue -Name "TRINO_S3_REGION"
if ([string]::IsNullOrWhiteSpace($region)) {
    Set-Item -Path "Env:TRINO_S3_REGION" -Value "eu-west-1"
    $region = "eu-west-1"
}

$endpoint = Get-EnvValue -Name "TRINO_S3_ENDPOINT"
if ([string]::IsNullOrWhiteSpace($endpoint)) {
    $accessKey = Get-EnvValue -Name "TRINO_S3_ACCESS_KEY"
    $secretKey = Get-EnvValue -Name "TRINO_S3_SECRET_KEY"
    if ($accessKey -eq "minioadmin" -and $secretKey -eq "minioadmin") {
        Set-Item -Path "Env:TRINO_S3_ENDPOINT" -Value "http://minio:9000"
    } else {
        Set-Item -Path "Env:TRINO_S3_ENDPOINT" -Value ("https://s3." + $region + ".amazonaws.com")
    }
}
Set-IfEmpty -Name "TRINO_S3_PATH_STYLE_ACCESS" -Value "false"

$pgRaw = Get-EnvValue -Name "TRINO_POSTGRES_TABLE"
$pgSchema = Get-EnvValue -Name "TRINO_POSTGRES_SCHEMA"
$pgTable = $pgRaw
if ($pgRaw -like "*.*") {
    $parts = $pgRaw.Split(".", 2)
    if ([string]::IsNullOrWhiteSpace($pgSchema)) {
        $pgSchema = $parts[0]
    }
    $pgTable = $parts[1]
}
Set-Item -Path "Env:TRINO_POSTGRES_SCHEMA" -Value $pgSchema
Set-Item -Path "Env:TRINO_POSTGRES_TABLE" -Value $pgTable

$required = @(
    "TRINO_MONGO_URI",
    "TRINO_MONGO_DATABASE",
    "TRINO_MONGO_COLLECTION",
    "TRINO_POSTGRES_JDBC_URL",
    "TRINO_POSTGRES_USER",
    "TRINO_POSTGRES_PASSWORD",
    "TRINO_POSTGRES_SCHEMA",
    "TRINO_POSTGRES_TABLE",
    "TRINO_S3_REGION",
    "TRINO_S3_ENDPOINT",
    "TRINO_S3_PATH_STYLE_ACCESS",
    "TRINO_S3_ACCESS_KEY",
    "TRINO_S3_SECRET_KEY",
    "TRINO_HIVE_SCHEMA",
    "TRINO_HIVE_SCHEMA_LOCATION"
)

$missing = @()
foreach ($name in $required) {
    if ([string]::IsNullOrWhiteSpace((Get-EnvValue -Name $name))) {
        $missing += $name
    }
}
if ($missing.Count -gt 0) {
    throw "Missing required variables in ${EnvFile}: $($missing -join ', ')"
}

$upExitCode = Invoke-DockerCompose -EnvFile $EnvFile -Arguments @("up", "-d", "--build")
if ($upExitCode -ne 0) { throw "docker compose up failed" }

$ready = $false
for ($i = 0; $i -lt 60; $i++) {
    $readyExitCode = Invoke-DockerCompose -EnvFile $EnvFile -Arguments @("exec", "-T", "trino", "trino") -InputText "SELECT 1;" -Quiet
    if ($readyExitCode -eq 0) {
        $ready = $true
        break
    }
    Start-Sleep -Seconds 2
}
if (-not $ready) {
    throw "Trino was not ready in time"
}

$hiveReady = $false
for ($i = 0; $i -lt 60; $i++) {
    $hiveReadyExitCode = Invoke-DockerCompose -EnvFile $EnvFile -Arguments @("exec", "-T", "trino", "trino") -InputText "SHOW SCHEMAS FROM hive;" -Quiet
    if ($hiveReadyExitCode -eq 0) {
        $hiveReady = $true
        break
    }
    Start-Sleep -Seconds 2
}
if (-not $hiveReady) {
    throw "Hive metastore was not ready in time"
}

$mongoDb = Get-EnvValue -Name "TRINO_MONGO_DATABASE"
$mongoCollection = Get-EnvValue -Name "TRINO_MONGO_COLLECTION"
$postgresSchema = Get-EnvValue -Name "TRINO_POSTGRES_SCHEMA"
$postgresTable = Get-EnvValue -Name "TRINO_POSTGRES_TABLE"
$hiveSchema = Get-EnvValue -Name "TRINO_HIVE_SCHEMA"

$mongoDbSql = Quote-Identifier -Name $mongoDb
$mongoCollectionSql = Quote-Identifier -Name $mongoCollection
$pgSchemaSql = Quote-Identifier -Name $postgresSchema
$pgTableSql = Quote-Identifier -Name $postgresTable
$hiveSchemaLiteralSql = $hiveSchema.Replace("'", "''")

$query = @"
SHOW CATALOGS;
SELECT count(*) AS mongo_rows FROM (SELECT 1 FROM mongodb.$mongoDbSql.$mongoCollectionSql LIMIT 1000);
SELECT count(*) AS postgres_rows FROM (SELECT 1 FROM postgresql.$pgSchemaSql.$pgTableSql LIMIT 1000);
SELECT count(*) AS hive_rows
FROM hive.information_schema.tables
WHERE table_schema = '$hiveSchemaLiteralSql';
SELECT *
FROM (
  SELECT 'mongo' AS source, count(*) AS rows FROM (SELECT 1 FROM mongodb.$mongoDbSql.$mongoCollectionSql LIMIT 1000)
  UNION ALL
  SELECT 'postgres' AS source, count(*) AS rows FROM (SELECT 1 FROM postgresql.$pgSchemaSql.$pgTableSql LIMIT 1000)
  UNION ALL
  SELECT 'hive_objects' AS source, count(*) AS rows
  FROM hive.information_schema.tables
  WHERE table_schema = '$hiveSchemaLiteralSql'
)
ORDER BY source;
"@

$queryExitCode = Invoke-DockerCompose -EnvFile $EnvFile -Arguments @("exec", "-T", "trino", "trino") -InputText $query
if ($queryExitCode -ne 0) { throw "Trino verification query failed" }

Write-Host "Trino verification passed"
