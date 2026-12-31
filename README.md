# genova

[![CircleCI](https://circleci.com/gh/metaps/genova.svg?style=shield)](https://circleci.com/gh/metaps/genova)
[![MIT License](http://img.shields.io/badge/license-MIT-blue.svg?style=flat)](LICENSE)

## Description

genova provides the ability to deploy and manage applications to [Amazon ECS](https://aws.amazon.com/ecs/).

## Overview

genova can deploy services on ECS clusters, perform standalone tasks, and execute scheduled tasks.

<img src="https://user-images.githubusercontent.com/1632478/210537641-14a7a307-7e89-4eb7-9108-bfbd3a26a18e.png" width="70%">

## Features

genova has the following features.

* YAML-based task definitions
* Various deployment methods
  * GitHub Actions (recommended)
  * Command Line Deploy
  * Slack
  * GitHub Webhooks
* Provides a web console to manage deployment status (self-hosted server only)

## How Deployment Works

genova runs in one of the following environments.

* [GitHub Actions runner](#deploy-from-github-actions) (recommended): No server is required.
* Self-hosted server: You build a server in your local environment or in an AWS environment. It is required to deploy from the command line, Slack or GitHub webhooks, and to use the web console. See [Getting started](https://github.com/metaps/genova/wiki/Getting-started).

When a deployment is requested, the following steps will be taken to deploy the application.

1. Acquire the repository to be deployed.
2. Obtain the Dockerfile and the deployment configuration file (`config/deploy.yml`) in the repository.
3. Build the Dockerfile based on the deployment configuration file.
4. Push the created image to AWS ECR.
5. Define tasks based on the task definition file (`config/deploy/xxx.yml`).
6. Register the created task definitions to Amazon ECS.
7. Update the service or scheduled task. if it is a Run task, execute the task.

_The AWS resources (services and scheduled tasks) to be deployed must be created in advance._

## Deploy from GitHub Actions

genova can deploy on a GitHub Actions runner without a genova server. MongoDB, Redis and Slack are not used, and the deployment log is written to the job log.

Define the workflows in the repository to be deployed.

```yaml
# .github/workflows/deploy.yml
name: deploy

on:
  workflow_dispatch:
    inputs:
      workflow:
        type: choice
        required: true
        options:
          - staging
      branch:
        description: If empty, the branch defined in each step is used.
        type: string
      note:
        type: string

concurrency:
  group: deploy
  queue: max

jobs:
  deploy:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: aws-actions/configure-aws-credentials@v6
        with:
          role-to-assume: arn:aws:iam::123456789012:role/GenovaDeployRole
          aws-region: ap-northeast-1

      - uses: metaps/genova@<release tag or commit SHA>
        with:
          workflow: ${{ inputs.workflow }}
          branch: ${{ inputs.branch }}
          note: ${{ inputs.note }}
          settings: |
            github:
              account: metaps
            workflows:
              - name: staging
                steps:
                  - repository: sample
                    branch: main
                    cluster: staging
                    type: service
                    resources:
                      - web
```

* The IAM role requires the permissions listed in [IAM policies required for deployment](https://github.com/metaps/genova/wiki/IAM-policies-required-for-deployment) and `ecr:BatchGetImage`, which recent versions of Docker need to push images. Pulling private base images from ECR also requires `ecr:GetDownloadUrlForLayer`.
* The latest commit of the branch is deployed, which may be newer than the commit that triggered the workflow or was tested by the preceding jobs.
* Specify a release tag or a commit SHA of genova instead of a branch, because the action can use the AWS role and the token. The trust policy of the role should also restrict `sub` to the branch or the environment that is allowed to deploy.
* `queue: max` keeps all waiting deployments. Without it, a new request cancels the one that is waiting. GitHub Enterprise Server 3.20 and 3.21 do not support it.
* The containers built by genova always use the image tag of the deployment, even if `latest` is specified in the task definition. Deployments of different services that share an ECR repository therefore do not use each other's image. A container that is not listed in `containers` of `config/deploy.yml` keeps the tag in the task definition. If it is `latest`, any deployment that pushes to the same ECR repository can change its image, so specify a fixed tag.
* `async_wait` is ignored. Every service update is monitored until it completes.
* The AWS session lasts one hour by default. If the deployment may take longer, set `role-duration-seconds` of `aws-actions/configure-aws-credentials` and the maximum session duration of the IAM role.
* `settings` has the same format as `config/settings.local.yml`. Do not write secrets in it.
* Runners do not keep the Docker build cache between jobs, so genova stores it in the ECR repository of each image with the tag `buildcache` and reuses the layers that have not changed. To disable it, set `docker.build.cache: false` in `settings`.
  * It is not used if the containerd image store is disabled in Docker on the runner.
  * The IAM role also requires `ecr:GetDownloadUrlForLayer`.
  * If image tags are immutable, exclude `buildcache` from the immutability. Otherwise, the cache is never updated after the first build.
  * The cache includes the layers of intermediate stages. Values passed as build arguments may remain in it, so restrict who can pull from the repository.
  * Replaced caches remain as untagged images. Delete them with an ECR lifecycle policy.
* The runner must have the same CPU architecture as the ECS tasks, unless `platform` is specified in `config/deploy.yml` and the runner can build for it.
* The genova image is pulled from GHCR when the action is referenced by `develop`, a version tag, or the full commit SHA of either. For other references, it is built on the runner, which takes a few minutes.
* `github.token` can only read the repository that runs the workflow and public repositories. To deploy another private repository, or to use private submodules, pass a token that can read them to `github-token`.
* `github.deployment_tag` requires `contents: write` in `permissions`, because the tag is pushed with `github-token`.
* The lock is not shared with a genova server. Do not deploy the same service from both at the same time. `concurrency` also applies only within one repository, so the same restriction applies to workflows in different repositories.

## More detailed documentation

See the [Wiki](https://github.com/metaps/genova/wiki).
