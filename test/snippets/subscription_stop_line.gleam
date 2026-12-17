import dream_postgres/listener.{type Subscription, get_subscription_channel}

/// A log line for a subscription that ends.
pub fn format_stop_line(subscription: Subscription) -> String {
  "stop listening on " <> get_subscription_channel(subscription)
}
