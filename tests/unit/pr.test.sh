# shellcheck shell=bash
# cicd pr: comment of the pipeline and required approvals.

API=https://api.github.com/repos/eagerminds/demo-app

_pr_project() {
  echo '1.0.0' > VERSION
  commit_all
  github_env 7
  github_pr 15
  export GITHUB_TOKEN=ghs_JOB-TOKEN
  mock_github_api
}

# --- comment -------------------------------------------------------------------

test_pr_comment_creates_the_comment() {
  _pr_project
  printf '## Report\n\nAll good.\n' > report.md
  gh_route GET "$API/issues/15/comments?per_page=100&page=1" 200 '[{"id":1,"body":"LGTM"}]'
  gh_route POST "$API/issues/15/comments" 201 '{"html_url":"https://github.com/eagerminds/demo-app/pull/15#issuecomment-9"}'
  run_cicd pr comment --file report.md
  assert_status 0
  assert_eq "$(jq -r .body "$TEST_TMP/gh/last-POST")" "<!-- cicd:cicd -->
## Report

All good."
  assert_eq "$(cat "$TEST_TMP/gh/auth")" "Authorization: Bearer ghs_JOB-TOKEN"
  assert_not_called "ghs_JOB-TOKEN"
  assert_contains "$ERR" "Commented on pull request #15"
}

test_pr_comment_updates_its_own_comment() {
  _pr_project
  echo 'second run' > report.md
  gh_route GET "$API/issues/15/comments?per_page=100&page=1" 200 \
    '[{"id":1,"body":"<!-- cicd:other -->\nx"},{"id":2,"body":"<!-- cicd:contract -->\nfirst run"}]'
  gh_route PATCH "$API/issues/comments/2" 200 '{"html_url":"https://github.com/eagerminds/demo-app/pull/15#issuecomment-2"}'
  run_cicd pr comment --file report.md --marker contract
  assert_status 0
  assert_eq "$(jq -r .body "$TEST_TMP/gh/last-PATCH")" "<!-- cicd:contract -->
second run"
  assert_not_contains "$(cat "$TEST_TMP/gh/requests")" "POST"
}

test_pr_comment_outside_a_pull_request_does_nothing() {
  echo '1.0.0' > VERSION
  commit_all
  github_env 7
  mock_github_api
  echo x > report.md
  run_cicd pr comment --file report.md
  assert_status 0
  assert_contains "$ERR" "Not a pull request pipeline"
  assert_eq "$(cat "$TEST_TMP/gh/requests")" ""
}

test_pr_comment_from_a_fork_warns() {
  _pr_project
  echo '{"pull_request":{"head":{"repo":{"fork":true}}}}' > "$TEST_TMP/event.json"
  export GITHUB_EVENT_PATH="$TEST_TMP/event.json"
  echo x > report.md
  gh_route GET "$API/issues/15/comments?per_page=100&page=1" 200 '[]'
  gh_route POST "$API/issues/15/comments" 403 '{"message":"Resource not accessible by integration"}'
  run_cicd pr comment --file report.md
  assert_status 0
  assert_contains "$ERR" "Pull requests from forks get a read-only token"
}

test_pr_comment_without_permission_fails() {
  _pr_project
  echo x > report.md
  gh_route GET "$API/issues/15/comments?per_page=100&page=1" 200 '[]'
  gh_route POST "$API/issues/15/comments" 403 '{"message":"Resource not accessible by integration"}'
  run_cicd pr comment --file report.md
  assert_status 1
  assert_contains "$ERR" "Resource not accessible by integration"
  assert_contains "$ERR" "pull-requests: write"
}

test_pr_comment_needs_the_file() {
  _pr_project
  run_cicd pr comment
  assert_status 2
  run_cicd pr comment --file missing.md
  assert_status 3
}

# --- approvals -----------------------------------------------------------------

_reviews() {
  gh_route GET "$API/pulls/15/reviews?per_page=100&page=1" 200 "$1"
}

test_pr_approvals_by_users() {
  _pr_project
  _reviews '[{"user":{"login":"Alice"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"},
             {"user":{"login":"bob"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"}]'
  run_cicd pr approvals --require alice,bob
  assert_status 0
  assert_contains "$ERR" "Approved by alice, bob"
}

test_pr_approvals_last_review_counts() {
  _pr_project
  _reviews '[{"user":{"login":"alice"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"},
             {"user":{"login":"alice"},"state":"COMMENTED","submitted_at":"2026-01-01T11:00:00Z"},
             {"user":{"login":"bob"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"},
             {"user":{"login":"bob"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T12:00:00Z"}]'
  run_cicd pr approvals --require "alice bob"
  assert_status 1
  assert_contains "$ERR" "needs the approval of bob"
  assert_not_contains "$ERR" "approval of alice"
}

test_pr_approvals_team_through_a_member() {
  _pr_project
  export CICD_APPROVALS_TOKEN=ghp_ORG-TOKEN
  _reviews '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"}]'
  gh_route GET "https://api.github.com/orgs/eagerminds/teams/api-owners/members?per_page=100&page=1" 200 \
    '[{"login":"dave"},{"login":"Carol"}]'
  run_cicd pr approvals --require eagerminds/api-owners
  assert_status 0
  assert_eq "$(cat "$TEST_TMP/gh/auth")" "Authorization: Bearer ghp_ORG-TOKEN" "teams read with the approvals token"
  assert_contains "$ERR" "eagerminds/api-owners: approved by Carol"
}

test_pr_approvals_team_needs_the_token() {
  _pr_project
  _reviews '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-01-01T10:00:00Z"}]'
  run_cicd pr approvals --require eagerminds/api-owners
  assert_status 2
  assert_contains "$ERR" "CICD_APPROVALS_TOKEN"
}

test_pr_approvals_from_a_file() {
  _pr_project
  echo '{"required":true,"approvers":["alice"],"reason":"2 breaking changes"}' > approval.json
  _reviews '[]'
  run_cicd pr approvals --require-file approval.json
  assert_status 1
  assert_contains "$ERR" "needs the approval of alice (2 breaking changes)"
}

test_pr_approvals_file_not_required() {
  _pr_project
  echo '{"required":false,"approvers":[]}' > approval.json
  run_cicd pr approvals --require-file approval.json
  assert_status 0
  assert_contains "$ERR" "No approval required"
  assert_eq "$(cat "$TEST_TMP/gh/requests")" ""
}

test_pr_approvals_without_approvers_needs_one_approval() {
  _pr_project
  echo '{"required":true,"approvers":[],"reason":"tickets API-7"}' > approval.json
  _reviews '[]'
  run_cicd pr approvals --require-file approval.json
  assert_status 1
  assert_contains "$ERR" "needs an approval (tickets API-7) and has none"
}

test_pr_approvals_locally_with_approved_by() {
  echo '1.0.0' > VERSION
  commit_all
  export CICD_APPROVED_BY="alice,eagerminds/api-owners"
  run_cicd pr approvals --require "alice,eagerminds/api-owners"
  assert_status 0
  assert_contains "$ERR" "CICD_APPROVED_BY replaces the reviews"
}

test_pr_approvals_outside_a_pull_request_does_nothing() {
  echo '1.0.0' > VERSION
  commit_all
  github_env 7
  mock_github_api
  run_cicd pr approvals --require alice
  assert_status 0
  assert_contains "$ERR" "approvals are checked in pull requests"
}

test_pr_approvals_rejects_invalid_input() {
  _pr_project
  run_cicd pr approvals
  assert_status 2
  run_cicd pr approvals --require 'alice;rm'
  assert_status 2
  echo '["alice"]' > approval.json
  run_cicd pr approvals --require-file approval.json
  assert_status 3
}
