module Collavre
class SlideViewChannel < ApplicationCable::Channel
  def subscribed
    stream_for [ current_user.id, params[:root_id] ]
  end

  def change(data)
    # `sender` lets the window that turned the page ignore its own echo.
    SlideViewChannel.broadcast_to([ current_user.id, params[:root_id] ], index: data["index"], sender: data["sender"])
  end
end
end
