# Upgrading

## Upgrading from 5.7

### Service parameters in `config/deploy.yml`

`desired_count`, `force_new_deployment` and `health_check_grace_period_seconds` of a service are now sent to ECS. Previously, they were ignored. **If `desired_count` is defined for a service that uses auto scaling, or whose number of tasks was changed outside genova, remove it before upgrading.** Otherwise, every deployment resets the number of tasks to that value.

### GitHub Actions integration

`POST /api/v2/github/actions/push` has been removed. If a GitHub Actions workflow calls this endpoint, directly or through `metaps/action-genova`, use one of the following instead.

* The [`metaps/genova` action](README.md#deploy-from-github-actions), which deploys on the runner.
* The GitHub webhook (`POST /api/v2/github/push`), which deploys on the genova server according to `auto_deploy`. It is triggered by every matching push and does not wait for CI. Use the action if the deployment must follow other jobs.

Like the removed endpoint, both deploy the latest commit of the branch, not the commit that the preceding jobs tested.

The removed endpoint received `github.secret_key` in a request header, and the webhook uses the same value to verify requests. Rotate it, update the webhook in GitHub, and delete the secret that was stored for the workflow.

### Loading of `config/deploy.yml` and task definitions

* The files can no longer create arbitrary Ruby objects with tags such as `!ruby/object`.
* `context` and `dockerfile` must be inside the repository.
* `config/deploy.yml` and the task definitions must be inside the repository, including the targets of symbolic links.
* The values of `build` are passed to Docker as they are. Previously, they were interpreted by a shell, so remove any escaping that was added for the shell.

### Failure of a service deployment

When a service update that is monitored synchronously fails or times out, the deployment now ends with an error. The CLI exits with status 1, and the remaining steps of a workflow or `auto_deploy` are not executed. Previously, the failure was only recorded and the next step was started.

If only the push of the deployment tag (`github.deployment_tag`) fails, the error is logged and the deployment is treated as successful, because ECS has already been updated.

### IAM permissions for ECR

genova now runs `docker login` for ECR, so a Dockerfile can use private ECR images in `FROM`. Pulling them requires `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer`.

### Failure of an image push

When pushing the image used by the task definition to ECR fails, the deployment now ends with an error before ECS is updated. Previously, the failure was ignored. A failure to push the `latest` tag is only logged as a warning, unless the task definition uses `latest`.

### Options of the `workflow` command

`thor genova:deploy workflow` now applies the following options. Previously, they were accepted and ignored. Check the scripts that specify them.

* `--branch` and `--tag` replace the branch of every step. If both are specified, `--branch` is used.
* `--interactive` asks for confirmation before deploying.

## Upgrading from 5.5 to 5.6

### MongoDB 9.0

The MongoDB image has been updated from 5.0 to 9.0. MongoDB can only be upgraded one major version at a time, so upgrade the data in the `db` volume through 6.0, 7.0 and 8.0 before starting 9.0.

Stop genova and back up the data first.

```shell
$ docker compose stop rails sidekiq slack cron
$ docker compose exec mongo mongodump --archive --gzip > mongodump.archive.gz
$ docker compose stop mongo
```

Start each version with the `db` volume, and raise `featureCompatibilityVersion` to that version.

```shell
$ VOLUME=genova_db  # Check the name with `docker volume ls`

$ docker run -d --name mongo-upgrade -v $VOLUME:/data/db mongo:6.0
$ docker exec mongo-upgrade mongosh --quiet --eval 'db.adminCommand({ setFeatureCompatibilityVersion: "6.0" })'
$ docker rm -f mongo-upgrade

$ docker run -d --name mongo-upgrade -v $VOLUME:/data/db mongo:7.0
$ docker exec mongo-upgrade mongosh --quiet --eval 'db.adminCommand({ setFeatureCompatibilityVersion: "7.0", confirm: true })'
$ docker rm -f mongo-upgrade

$ docker run -d --name mongo-upgrade -v $VOLUME:/data/db mongo:8.0
$ docker exec mongo-upgrade mongosh --quiet --eval 'db.adminCommand({ setFeatureCompatibilityVersion: "8.0", confirm: true })'
$ docker rm -f mongo-upgrade
```

Wait a few seconds after `docker run` until MongoDB accepts connections before running `docker exec`.

Then start genova with MongoDB 9.0.

```shell
$ docker compose up -d
```

`featureCompatibilityVersion` stays at 8.0 at this point, so you can still go back to `mongo:8.0` if a problem occurs. After confirming that genova works, raise it to 9.0.

```shell
$ docker compose exec mongo mongosh --quiet --eval 'db.adminCommand({ setFeatureCompatibilityVersion: "9.0", confirm: true })'
```

## Upgrading from 5.4 to 5.5

### Docker Compose and Buildx

`docker-compose.yml` now builds the `base` image as a dependency of the other services (`additional_contexts: base: service:base`). This requires Docker Compose v5 or later and Docker Buildx 0.17.0 or later. With older versions, `docker compose build` fails with an error such as `failed to get build context base` or `compose build requires buildx 0.17.0 or later`.

```shell
$ docker compose version
$ docker buildx version
```

### Rebuild and restart

The gem dependencies have been updated (e.g. Sidekiq 7.3.10), and new parameters have been added to `config/settings.yml`. Rebuild the images and restart all containers.

```shell
$ docker compose build
$ docker compose up -d
```

If the containers are not restarted, errors such as `undefined method 'note_required' for nil` may occur because the new settings are not loaded.

### New optional settings

The following settings have been added. They are optional, and the behavior does not change if they are not set.

```yaml
# config/settings.local.yml

# Require a note for deployments started by users.
deploy:
  note_required: true

# Log in to a private Docker registry before building images.
docker:
  registry:
    url: dhi.io
    # Values starting with `arn:aws:secretsmanager:` are read from Secrets Manager, others from SSM Parameter Store.
    username_secret: /genova/docker/username
    password_secret: /genova/docker/password
```

The credentials of the private registry can also be set in `.env` with `DOCKER_REGISTRY_URL`, `DOCKER_REGISTRY_USER` and `DOCKER_REGISTRY_PASSWORD`.

## Upgrading from 5.3 to 5.4

The evaluation of `slack.permissions` has changed.
Previously, a Slack deployment was allowed if the user was permitted by either the `repository` or the `cluster` policy. Now the user must be permitted by every configured policy. A policy that is not configured is not evaluated.

If you configure both policies with different users, add the users to both policies.

```yaml
# config/settings.local.yml

slack:
  permissions:
    - policy: repository
      resources:
        - '*'
      allow_users:
        - U***
```

The `workflow` policy did not work correctly in previous versions. Workflow deployments from Slack were not restricted when the policy was not configured, and failed for all users when it was configured. After upgrading, configure the `workflow` policy if you want to restrict workflow deployments.

After changing the settings, genova must be restarted.

## Upgrading from 4.2 to 5.0

Contains updates to `node_modules`. Please update the package using the yarn command.

```shell
$ docker-compose run --rm --entrypoint yarn rails
```

## Upgrading from 4.1 to 4.2

The volume mount directory for `node_modules` has changed. Therefore, if you try to start it after building in the existing environment, you will get an `error Command "vite" not found.` error.
In that case, please run `docker volume genova_node_modules` to remove the existing volume and then run the rebuild.

## Upgrading from 4.0 to 4.1

The genova configuration parameter `slack.channel` is obsolete. Use `slack.channel_id` instead.
The `channel_id` can be obtained from the URL by opening the channel in your browser.

```yaml
# config/settings.local.yml

slack:
  -) channel: genova
  +) channel_id: C***
```

This issue is related to an Issue of slack-ruby-client used by genova.

* [translation from channel name to ID is prone to failure ](https://github.com/slack-ruby/slack-ruby-client/issues/271)
* [How to find Slack Team ID / Channel ID](https://feedly.helpscoutdocs.com/article/648-how-to-find-slack-channel-id)

After changing the settings, genova must be restarted.

## Upgrading from 3.2 to 4.0

Some parameter names in `settings.yml` have been changed.
If you have overwritten parameters in `settings.local.yml`, you need to change the parameter names.

* `aws.service.ecr` -> `ecr`
* `aws.service.ecs` -> `ecs`
* `deploy.polling_interval` -> `ecs.polling_interval`
* `deploy.wait_interval` -> `ecs.wait_interval`
* `thread_conversion` -> (Destroyed)

Upgrading to 4.0 requires a rebuild of genova.

```zsh
$ docker-compose stop
$ docker-compose build
$ docker-compose up -d
```
