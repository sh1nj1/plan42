# frozen_string_literal: true

admin_attributes = { email: "admin@example.com", system_admin: true }
Rails.application.load_seed unless Collavre::User.exists?(admin_attributes)
admin = Collavre::User.find_by!(admin_attributes)
gateway = Collavre::AgentGateway.find_or_create_by!(owner: admin, tenant_id: "compose-local") do |record|
  record.name = "Local Docker Gateway"
  record.connection_mode = :reverse
end

gateway.with_lock do
  if ARGV.include?("reregister")
    gateway.revoke_tunnel_credential!
    FileUtils.rm_f("/gateway/credential.json")
  end

  path = "/gateway/registration-token"
  if !gateway.tunnel_registered? && !(gateway.tunnel_registration_pending? && File.file?(path))
    File.write("#{path}.tmp", gateway.issue_tunnel_registration_token!, perm: 0o600)
    File.rename("#{path}.tmp", path)
  end
end
