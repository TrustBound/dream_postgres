//// Reads the channel of a subscription, so a test can check it.

import dream_postgres/listener.{type Subscription, get_subscription_channel}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}

/// The channel of the subscription in the result.
pub fn read_subscription_channel(
  result: MatchResult(Subscription),
) -> MatchResult(String) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(subscription) -> MatchOk(get_subscription_channel(subscription))
  }
}
