module CollavreSlack
  module Creatives
    class SlackIntegrationsController < ApplicationController
      include Collavre::IntegrationSetup
      include Collavre::IntegrationPermission

      before_action :set_creative
      before_action :set_origin
      before_action :ensure_read_permission, only: %i[index badge]

      def index
        @links = SlackChannelLink.where(creative: @origin)
        respond_to do |format|
          format.json do
            slack_account = Current.user ? SlackAccount.find_by(user: Current.user) : nil
            channels = slack_account ? fetch_channels(slack_account) : []

            render json: {
              connected: slack_account.present?,
              channels: channels,
              links: @links.map { |link|
                {
                  id: link.id,
                  channel_id: link.channel_id,
                  channel_name: link.channel_name,
                  last_synced_at: link.last_synced_at
                }
              }
            }
          end
          format.html
        end
      end

      def create
        unless @creative.has_permission?(Current.user, :feedback)
          render json: { success: false, error: integration_forbidden_message }, status: :forbidden
          return
        end

        # Find the user's Slack account
        slack_account = if params[:slack_account_id].present?
          SlackAccount.find_by!(id: params[:slack_account_id], user: Current.user)
        else
          SlackAccount.find_by(user: Current.user)
        end

        unless slack_account
          render json: { success: false, error: I18n.t("collavre_slack.errors.no_slack_account") }, status: :unprocessable_entity
          return
        end

        service = SlackIntegrationService.new(user: Current.user, slack_account: slack_account)
        link = service.link_channel(creative: @origin, channel_id: params[:channel_id], channel_name: params[:channel_name])

        if link.persisted?
          render json: { success: true, link: { id: link.id, channel_id: link.channel_id, channel_name: link.channel_name } }, status: :created
        else
          render json: { success: false, error: link.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end
      end

      def badge
        links = SlackChannelLink.where(creative: @origin)
        render json: {
          links: links.map { |link|
            { channel_name: link.channel_name }
          }
        }
      end

      def destroy
        link = SlackChannelLink.find(params[:id])
        unless link.creative_id == @origin.id
          render json: { success: false, error: I18n.t("collavre_slack.errors.not_found") }, status: :not_found
          return
        end

        unless @creative.has_permission?(Current.user, :feedback)
          render json: { success: false, error: integration_forbidden_message }, status: :forbidden
          return
        end

        SlackIntegrationService.new(user: Current.user, slack_account: link.slack_account).unlink_channel(link)
        render json: { success: true }
      end

      private

      def integration_forbidden_message
        I18n.t("collavre_slack.errors.forbidden")
      end

      def fetch_channels(slack_account)
        client = SlackClient.new(access_token: slack_account.access_token)
        client.list_all_channels.map do |channel|
          { id: channel[:id], name: channel[:name] }
        end
      rescue StandardError => e
        Rails.logger.error("Failed to fetch Slack channels: #{e.message}")
        []
      end
    end
  end
end
