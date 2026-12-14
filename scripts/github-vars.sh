#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
repo=$(git remote get-url origin|sed -E 's|^.*github.com[:/]||;s|\.git$||')
[[ "$repo" = */ci-bekkhan-tleuov-4307-alumni-mentors ]]
gh variable set CLUSTER -R "$repo" --body "$P"
gh variable set REGISTRY -R "$repo" --body "$(platform .registry)"
gh variable set DEPLOY_ROLE -R "$repo" --body "$(platform .ci)"
gh variable set CLOUD_ENABLED -R "$repo" --body true
