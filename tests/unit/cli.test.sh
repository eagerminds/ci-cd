# shellcheck shell=bash
# Option parsing, precedence and validation.

test_flag_env_default_precedence() {
  load_lib
  usage() { :; }
  export CICD_EKS_CLUSTER=from-env
  cli_parse "cluster= namespace=" --cluster from-flag
  assert_eq "$(opt cluster CICD_EKS_CLUSTER)" "from-flag"
  assert_eq "$(opt namespace CICD_EKS_NAMESPACE default-ns)" "default-ns"
  unset OPT_CLUSTER
  assert_eq "$(opt cluster CICD_EKS_CLUSTER)" "from-env"
}

test_equals_syntax_and_repeatable() {
  load_lib
  cli_parse "set+ wait" --set a=1 --set=b=2 --wait=false
  assert_eq "$(opt_list set)" $'a=1\nb=2'
  assert_eq "$(opt_bool wait "" true)" "false"
}

test_env_list_is_whitespace_separated() {
  load_lib
  export CICD_HELM_SET="a=1 b=2"
  cli_parse "set+"
  assert_eq "$(opt_list set CICD_HELM_SET)" $'a=1\nb=2'
}

test_unknown_option_is_usage_error() {
  run_cicd build --nope
  assert_status 2
  assert_contains "$ERR" "Unknown option: --nope"
}

test_missing_value_is_usage_error() {
  run_cicd build --args
  assert_status 2
  assert_contains "$ERR" "requires a value"
}

test_invalid_boolean() {
  run_cicd sonar --skip=maybe
  assert_status 2
  assert_contains "$ERR" "expects true or false"
}

test_unknown_operation() {
  run_cicd explode
  assert_status 2
  assert_contains "$ERR" "Unknown operation"
}

test_help_for_every_operation() {
  local op
  for op in info version build test sonar package publish deploy rollback release; do
    run_cicd "$op" --help
    assert_status 0
    assert_contains "$OUT" "Usage: cicd $op"
  done
}

test_validators() {
  load_lib
  ( validate_enum label x "a|b" ) 2>/dev/null && fail "enum should reject"
  ( validate_s3_uri label "http://bucket" ) 2>/dev/null && fail "s3 uri should reject"
  ( validate_s3_uri label "s3://my-bucket/prefix" ) || fail "s3 uri should accept"
  ( validate_duration label 10m ) || fail "duration should accept 10m"
  assert_eq "$(duration_to_seconds 10m)" "600"
  assert_eq "$(duration_to_seconds 2h)" "7200"
  assert_eq "$(duration_to_seconds 45)" "45"
}
