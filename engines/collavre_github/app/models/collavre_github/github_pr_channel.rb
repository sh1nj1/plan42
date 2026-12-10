module CollavreGithub
  class GithubPrChannel < Collavre::Channel
    self.table_name = "channels"

    before_create :initialize_discussion_tracking
    after_destroy_commit :broadcast_chips_changed

    def repo_full_name
      config["repo_full_name"]
    end

    def pr_number
      config["pr_number"].to_i
    end

    def pr_url
      "https://github.com/#{repo_full_name}/pull/#{pr_number}"
    end

    def label
      t("label", number: pr_number)
    end

    # Chip fallbacks: derived directly from config so the chip can render the
    # full "PR #N" + URL immediately on attach, without waiting for the first
    # webhook event to populate latest_label / latest_link.
    def default_label
      label
    end

    def default_link
      pr_url
    end

    def badge_state
      pr_state
    end

    def badge_title
      I18n.t("collavre_github.channel.pr.badge.#{pr_state}", default: pr_state.to_s)
    end

    # PR lifecycle state used by the chip badge color. Defaults to "open" so
    # freshly attached channels render the green badge before any close event
    # has been received. Persisted in `config` to avoid a schema change for a
    # channel-subtype-specific concern.
    PR_STATES = %w[open merged closed_without_merge].freeze
    PENDING_WORKFLOW_EVENT = "pending_workflow_event"

    def pr_state
      state = config["pr_state"].to_s
      PR_STATES.include?(state) ? state : "open"
    end

    # Symmetric with the reader: refuse to persist values outside PR_STATES
    # rather than silently downgrading to "open" at read time. Without this
    # any caller that mistypes (e.g. "merged_") would corrupt the badge color
    # with no error surfaced.
    def pr_state=(value)
      value = value.to_s
      raise ArgumentError, "Invalid pr_state: #{value.inspect}" unless PR_STATES.include?(value)
      self.config = config.merge("pr_state" => value)
    end

    # Keep a single monitor when identity repair meets a channel that a user
    # already attached under the canonical repository name. The explicit
    # canonical channel survives; topic comments are not owned by channels, so
    # removing the obsolete routing row loses no timeline content.
    def synchronize_repository_name!(canonical_full_name)
      return self if repo_full_name == canonical_full_name

      survivor = self.class
        .where(topic_id: topic_id, pr_number: pr_number)
        .where("LOWER(repo_full_name) = ?", canonical_full_name.to_s.downcase)
        .where.not(id: id)
        .first

      if survivor
        if preferred_over?(survivor)
          self.class.transaction do
            survivor.destroy!
            update!(config: config.merge("repo_full_name" => canonical_full_name))
          end
          return self
        end

        survivor.update!(
          config: survivor.config.merge("repo_full_name" => canonical_full_name)
        )
        destroy!
        survivor
      else
        update!(config: config.merge("repo_full_name" => canonical_full_name))
        self
      end
    end

    def attached_message
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: attached_message_text,
        label: label,
        link: pr_url
      )
    end

    # Without a webhook (localhost install) events arrive by polling, so the
    # user is told updates can lag by up to one poll interval.
    def attached_message_text
      text = t("attached_message", label: label, url: pr_url)
      return text unless CollavreGithub::WebhookEndpoint.loopback?

      "#{text}\n\n#{t('polling_notice')}"
    end

    # Shown when GitHub's delivery could not be authenticated. Renders this
    # channel's OWN stored repo name, never the rejected payload's — the
    # payload is unverified by definition at the point this is built.
    def auth_failure_message
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("auth_failure_message", repo: repo_full_name, label: label, url: pr_url),
        label: label,
        link: pr_url
      )
    end

    # Closing message for `state` (merged / closed_without_merge). Public so
    # the out-of-band corrector (PrChannelStateUpdater) posts the exact same
    # text the webhook would have, instead of maintaining a second copy.
    def closed_message(state = pr_state)
      verb = state.to_s == "merged" ? t("state_merged") : t("state_closed")
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("closed_message", label: label, verb: verb),
        label: label,
        link: pr_url
      )
    end

    def reopened_message
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("reopened_message", label: label, url: pr_url),
        label: label,
        link: pr_url
      )
    end

    def blocker_message(key, **options)
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t(key, label: label, url: pr_url, **options),
        label: label,
        link: pr_url
      )
    end

    def discussion_poll_since
      config["discussion_poll_since"]&.to_time || last_event_at || created_at
    end

    def start_discussion_tracking!(since = discussion_poll_since)
      return if config.key?("discussion_poll_since")

      update!(config: config.merge("discussion_poll_since" => since.iso8601(6)))
    end

    # Both callers hold the channel lock so the message and its GitHub ID commit together.
    # A closing event also records, in the same transaction as the detach, that
    # +delivery+ still owes this topic's creative its workflow event.
    def deliver_event!(event:, payload:, delivery: nil)
      definition = PrDiscussionEvent::EVENTS[event]
      external_id = payload.dig(definition.resource, "id") if definition
      key = "#{event}:#{external_id}" if external_id.present?
      delivered = config.fetch("discussion_event_ids", [])
      return if key && delivered.include?(key)

      injected = handle(event: event, payload: payload)
      return unless injected

      start_discussion_tracking! if definition
      comment = inject_into_topic!(injected)
      update!(config: config.merge("discussion_event_ids" => delivered + [ key ])) if key
      return unless event == "pull_request" && payload["action"] == "closed"

      self.config = config.merge(PENDING_WORKFLOW_EVENT => { "comment_id" => comment.id, "delivery" => delivery })
      detach!
    end

    # The closing comment whose workflow event +delivery+ has not dispatched
    # yet. Only the delivery that closed the channel owns it, so a redelivery
    # retries the dispatch while any other delivery leaves it alone.
    def pending_workflow_comment(delivery)
      pending = config[PENDING_WORKFLOW_EVENT]
      return unless pending.is_a?(Hash) && pending["delivery"] == delivery

      Collavre::Comment.find_by(id: pending["comment_id"])
    end

    def workflow_event_dispatched!
      update!(config: config.except(PENDING_WORKFLOW_EVENT)) if config.key?(PENDING_WORKFLOW_EVENT)
    end

    def handle(event:, payload:)
      return handle_pull_request(payload) if event == "pull_request"

      definition = PrDiscussionEvent::EVENTS[event]
      return unless definition && payload["action"] == definition.action
      return if event == "issue_comment" && !payload.dig("issue", "pull_request")

      send(definition.handler, payload.fetch(definition.resource))
    end

    private

    def initialize_discussion_tracking
      # GitHub event timestamps have second precision.
      self.config = config.reverse_merge("discussion_poll_since" => (created_at || Time.current).iso8601)
    end

    def preferred_over?(other)
      (lifecycle_priority(self) <=> lifecycle_priority(other)) == 1
    end

    def lifecycle_priority(channel)
      [
        channel.active? ? 1 : 0,
        channel.dismissed? ? 0 : 1
      ]
    end

    def handle_pull_request(payload)
      return nil unless payload["action"] == "closed"
      pr = payload["pull_request"]
      new_state = pr["merged"] ? "merged" : "closed_without_merge"

      # pr_state is updated atomically with the closing comment: the dispatch
      # path wraps both `handle` and `inject_into_topic!` in a single with_lock
      # transaction, so an inject failure rolls this update back too. That is
      # the intended behavior — we don't want the chip to flash merged/closed
      # without the matching closing message in the timeline.
      self.pr_state = new_state
      save!

      closed_message(new_state)
      # Detach is performed by the webhook controller AFTER injecting this
      # message, so the chip stays visible until the closing comment lands.
    end

    def handle_review_submitted(review)
      body = review["body"].to_s
      return nil if body.strip.empty?

      author = review.dig("user", "login")
      return nil if ignored_actor?(author)
      state = review["state"]
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("review_submitted_message", author: author, state: state, label: label, body: body),
        label: label,
        link: pr_url
      )
    end

    def handle_review_comment(comment)
      author = comment.dig("user", "login")
      return nil if ignored_actor?(author)
      path = comment["path"]
      line = comment["line"]
      body = comment["body"].to_s

      location =
        if path && line
          t("review_comment_location_path_line", path: path, line: line)
        elsif path
          t("review_comment_location_path", path: path)
        else
          ""
        end
      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("review_comment_message", author: author, label: label, location: location, body: body),
        label: label,
        link: pr_url
      )
    end

    def handle_issue_comment(comment)
      author = comment.dig("user", "login")
      return nil if ignored_actor?(author)
      body = comment["body"].to_s

      Collavre::Channel::InjectedMessage.new(
        speaker: channel_bot_user,
        message: t("comment_message", author: author, label: label, body: body),
        label: label,
        link: pr_url
      )
    end

    def ignored_actor?(login)
      Array(config["ignore_actor_logins"]).include?(login)
    end

    def t(key, **opts)
      I18n.t("collavre_github.channel.pr.#{key}", **opts)
    end

    # Find the channel bot user. Falls back to creating the row when missing
    # (e.g. migrations applied but `db:seed` was skipped). Without this
    # fallback every PR webhook would raise RecordNotFound and the event
    # would be silently dropped by the controller's rescue.
    def channel_bot_user
      @channel_bot_user ||=
        Collavre::User.find_by(email: Collavre::Channel::BOT_EMAIL) ||
          ensure_channel_bot_user!
    end

    def ensure_channel_bot_user!
      email = Collavre::Channel::BOT_EMAIL
      user = Collavre::User.find_or_initialize_by(email: email)
      user.name = Collavre::Channel::BOT_NAME
      user.password = SecureRandom.hex(32) if user.new_record?
      user.email_verified_at ||= Time.current
      user.searchable = false if user.respond_to?(:searchable=)
      user.llm_vendor = nil
      user.save!
      user
    end
  end
end
