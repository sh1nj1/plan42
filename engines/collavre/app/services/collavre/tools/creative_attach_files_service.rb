module Collavre
require "sorbet-runtime"
require "rails_mcp_engine"
module Tools
  class CreativeAttachFilesService
    extend T::Sig
    extend ToolMeta
    include Collavre::PublicAssetsHelper

    tool_name "creative_attach_files_service"
    tool_description "Attach inline, agent-generated TEXT content (markdown, html, svg, plain text) to a Creative. The content is stored as an ActiveStorage blob and each file goes into its own new child Creative under the target, named after the file; the target's own description is not changed. Each attachment in the response carries the child's `creative_id` and a download URL; use that id with creative_remove_attachment_service or creative_list_attachments_service. Anyone may fetch it only while they can read the Creative: publicly shared attachments get a CDN-cached /public-assets URL, others an app-host URL authorized per request (session or bearer token).\n\nUse this for content the agent produced as text (notes, generated markdown/html/svg).\n\nFor BINARY files already on disk (png, mp4, pdf), use the CLI `collavre attach --creative <id> --file <path>` instead — it uploads the raw bytes over a bearer multipart HTTP endpoint without base64 bloat.\n\nRequires :write permission on the target Creative. A Creative with inherited ai_write_policy=review stores a draft in History for approval."

    tool_param :creative_id, description: "ID of the Creative to attach content to.", required: true
    tool_param :files, description: "Array of objects: { filename, content, content_type? }. `content` is the literal UTF-8 text to store (e.g. markdown/html/svg source). `content_type` is inferred from the filename when omitted.", required: true

    sig { params(creative_id: Integer, files: T::Array[T::Hash[String, T.untyped]]).returns(T::Hash[Symbol, T.untyped]) }
    def call(creative_id:, files:)
      raise "Current.user is required" unless Current.user

      creative = Creative.find_by(id: creative_id)
      return { error: "Creative not found", id: creative_id } unless creative
      unless creative.has_permission?(Current.user, :write)
        return { error: "No write permission on Creative", id: creative_id }
      end
      unless creative.attachments_embeddable?
        return { error: "Cannot attach files to GitHub-synced content", id: creative_id }
      end
      return { error: "No files provided" } if files.blank?
      # Validate the entire payload before creating any blob, so a bad entry
      # later in the array never leaves an orphaned blob from an earlier one.
      return { error: "Each file requires a filename" } if files.any? { |f| f["filename"].to_s.blank? }

      origin = creative.effective_origin
      Creatives::AiWritePolicy.capture(
        creatives: [ creative, origin, *Creatives::ProgressPropagationTargets.new(origin).call ],
        anchor: Creatives::AiWritePolicy.agent_anchor || creative
      ) { attach_files(creative, files) }
    end

    private

    def attach_files(creative, files)
      blobs = files.map do |f|
        name = f["filename"].to_s
        content = f["content"].to_s

        ActiveStorage::Blob.create_and_upload!(
          io: StringIO.new(content),
          filename: name,
          content_type: f["content_type"].presence || Marcel::MimeType.for(name: name) || "text/plain"
        )
      end

      children = blobs.map { |blob| Creatives::AttachmentChild.create!(parent: creative, blob: blob) }

      {
        success: true,
        creative_id: creative.id,
        note: I18n.t("collavre.tools.creative_attachment_child.note"),
        attachments: blobs.zip(children).map { |b, child|
          {
            creative_id: child.id,
            signed_id: b.signed_id,
            filename: b.filename.to_s,
            content_type: b.content_type,
            byte_size: b.byte_size,
            url: attachment_access_url(b)
          }
        }
      }
    end
  end
end
end
