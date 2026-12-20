require_relative "../app"
require_relative "../push"
require_relative "../jobs/push_queue"

module Campfire
  # A browser's push subscriptions, from Rails' Users::PushSubscriptionsController. Without
  # VAPID keys none of this exists.
  module PushHelpers
    # Each message is sent to every subscription its readers have, so one person can't make
    # it thousands. A browser posts its subscription again on each visit, so it stays.
    MAX_SUBSCRIPTIONS = 20

    def push!
      not_found! unless Push.enabled?
    end

    # The browser posts {"push_subscription": {"endpoint", "p256dh_key", "auth_key"}}. A
    # subscription it already has is touched, so it stays one row.
    def subscribe
      push!
      posted = posted_subscription
      user_id = current_user_id
      token = session["token"].to_s
      agent = header("user-agent").to_s
      signed_in = false
      # A new password ends every session and subscription. A request that signed in just before
      # mustn't put one back, so the session is checked under the write lock of the save.
      Store.write do
        if Store::Users.session?(token)
          signed_in = true
          keep_subscription(user_id, posted, agent)
        end
      end
      halt signed_in ? 200 : 401
    end

    # The posted subscription, or 422.
    def posted_subscription
      params = json_body
      fields = params.is_a?(Hash) ? params["push_subscription"] : nil
      halt 422, {error: "push_subscription"} unless fields.is_a?(Hash)

      posted = SpinWebPush::Subscription.new(endpoint: fields["endpoint"].to_s, p256dh: fields["p256dh_key"].to_s,
        auth: fields["auth_key"].to_s)
      halt 422, {error: "endpoint"} unless SpinWebPush.permitted_endpoint?(posted.endpoint)
      halt 422, {error: "keys"} unless SpinWebPush.valid_keys?(posted.p256dh, posted.auth)

      posted
    end

    # Saves or touches the subscription, keeping a person's newest MAX_SUBSCRIPTIONS.
    def keep_subscription(user_id, posted, agent)
      now = Store.now
      rows = Store[:push_subscriptions]
      mine = rows.where(user_id: user_id, endpoint: posted.endpoint, p256dh_key: posted.p256dh, auth_key: posted.auth)
      if mine.any?
        mine.update(updated_at: now)
      else
        rows.insert(user_id: user_id, endpoint: posted.endpoint, p256dh_key: posted.p256dh, auth_key: posted.auth,
          user_agent: agent, created_at: now, updated_at: now)
      end
      all = rows.where(user_id: user_id)
      all.exclude(id: all.reverse_order(:updated_at, :id).limit(MAX_SUBSCRIPTIONS).select(:id)).delete
    end

    def own_subscription(id) = Store[:push_subscriptions].where(id: id, user_id: current_user_id)
  end

  class App < Road
    extend PushHelpers

    get "/users/me/push_subscriptions" do
      push!
      rows = Store[:push_subscriptions].where(user_id: current_user_id).order(:id).select(:id, :endpoint, :user_agent).all
      subscriptions = rows.map { |row| UI::PushSubscription.new(id: row["id"].to_i, endpoint: row["endpoint"].to_s, user_agent: row["user_agent"].to_s) }
      page = new_page("Push notification subscriptions")
      page.back = "/users/me/profile"
      page.nav = Views.link_back(page.back)
      show page, Views.users_push_subscriptions_index(subscriptions: subscriptions)
    end

    post("/users/me/push_subscriptions") { subscribe }

    delete "/users/me/push_subscriptions/:id(int)" do |id|
      push!
      own_subscription(id).delete
      redirect "/users/me/push_subscriptions", 303
    end

    post "/users/me/push_subscriptions/:id(int)/test_notifications" do |id|
      push!
      not_found! if own_subscription(id).empty?
      Jobs::PushQueue.enqueue_test(id)
      redirect "/users/me/push_subscriptions", 303
    end
  end
end
