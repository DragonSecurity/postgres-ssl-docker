# postgres-ssl-docker

The official [PostgreSQL image](https://hub.docker.com/_/postgres), versions 18
and 19, with TLS turned on by default. Images are published to GHCR and signed with
[cosign](https://github.com/sigstore/cosign).

```text
ghcr.io/dragonsecurity/postgres-ssl-docker
```

The image is built for `linux/amd64`.

## Tags

Release tags carry the Postgres version and our own version. For example, on
Postgres 18:

| Tag | Moves? | Use |
|---|---|---|
| `18.7-dragonsecurity-1.0.0` | No | Pin an exact build |
| `18.7-dragonsecurity` | Yes | Newest build on Postgres 18.7 |
| `18-dragonsecurity` | Yes | Newest build on Postgres 18 |

Postgres 19 has the same tags, starting with `19`, from version 1.1.0 of this
image.

`latest`, `main` and `vX.Y.Z` are Postgres 18 for now. Avoid them for a real
database: they can move to a new Postgres major version, which will not start on
an existing data directory until it has been upgraded with `pg_upgrade`. The same
applies to switching from an `18` tag to a `19` tag yourself.

## Quick start

```sh
docker run -d --name postgres \
  -e POSTGRES_PASSWORD=change-me \
  -v pgdata:/var/lib/postgresql \
  -p 5432:5432 \
  ghcr.io/dragonsecurity/postgres-ssl-docker:18-dragonsecurity
```

Connect over TLS:

```sh
psql "host=localhost user=postgres sslmode=require"
```

Everything the official image supports, such as its environment variables and
`/docker-entrypoint-initdb.d`, works the same way here.

TLS is available but not enforced: a client that asks for `sslmode=disable` can
still connect without it. To refuse those connections, use `hostssl` instead of
`host` in `pg_hba.conf`.

## Certificates

The server uses these two files:

| File | Mode | Owner |
|---|---|---|
| `/var/lib/postgresql/server.key` | `400` or `600` | `postgres` |
| `/var/lib/postgresql/server.crt` | `400`, `600` or `644` | `postgres`, or anyone if `644` |

### Self-signed (default)

If neither file exists, the container generates a self-signed certificate for
`localhost` and `127.0.0.1`. It is kept in the data volume.

It is **valid for 365 days and is not renewed automatically**. To replace it,
delete both files and restart the container.

To have a client on the same machine verify it:

```sh
docker cp postgres:/var/lib/postgresql/server.crt .
psql "host=localhost user=postgres sslmode=verify-full sslrootcert=server.crt"
```

### Your own certificate

Mount both files:

```sh
docker run -d --name postgres \
  -e POSTGRES_PASSWORD=change-me \
  -v pgdata:/var/lib/postgresql \
  -v "$PWD/server.key:/var/lib/postgresql/server.key:ro" \
  -v "$PWD/server.crt:/var/lib/postgresql/server.crt:ro" \
  -p 5432:5432 \
  ghcr.io/dragonsecurity/postgres-ssl-docker:18-dragonsecurity
```

With a read-only mount the container cannot fix ownership, so the key must
already belong to the image's `postgres` user (UID 999). Without `:ro`, the
container changes the owner of the mounted files itself.

The container refuses to start if only one of the files is present, or if the
key can be read by group or others.

## Postgres settings

Pass server settings as arguments. TLS stays on:

```sh
docker run -d -e POSTGRES_PASSWORD=change-me \
  ghcr.io/dragonsecurity/postgres-ssl-docker:18-dragonsecurity -c max_connections=200
```

To turn TLS off, pass `-c ssl=off`.

## Verify the image signature

Every published image is signed by this repository's
[publish workflow](.github/workflows/docker-publish.yml) using GitHub's identity,
so there is no public key to download. [Install cosign](https://docs.sigstore.dev/cosign/system_config/installation/),
then run:

```sh
cosign verify ghcr.io/dragonsecurity/postgres-ssl-docker:18-dragonsecurity \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/DragonSecurity/postgres-ssl-docker/\.github/workflows/docker-publish\.yml@refs/(heads/main|tags/v.+)$'
```

The command exits with an error if the image is unsigned or was signed by
anything other than that workflow on `main` or a version tag.

A tag can move after you check it. To run exactly what you verified, take the
`docker-manifest-digest` from the output and use it in place of the tag:

```text
ghcr.io/dragonsecurity/postgres-ssl-docker@sha256:<digest>
```
