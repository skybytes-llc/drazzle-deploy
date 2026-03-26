# ---------------------------------------------------------------------------
# Drazzle Server — Outputs
# ---------------------------------------------------------------------------

output "01_drazzle_url" {
  description = "Open this URL in your browser (wait ~5 minutes after deployment)"
  value       = "http://${oci_core_instance.drazzle.public_ip}:8420"
}

output "02_server_ip" {
  description = "Server IP address — enter this in the Drazzle app"
  value       = oci_core_instance.drazzle.public_ip
}

output "03_admin_password" {
  description = "SSH into the server and run: sudo cat /opt/drazzle/data/.admin-password"
  value       = "Run this command on the server to get your password: sudo cat /opt/drazzle/data/.admin-password"
}

output "04_next_steps" {
  description = "What to do next"
  value       = "Wait ~5 minutes for setup to finish, then open the URL above. Username: admin. Password: see output 03."
}
