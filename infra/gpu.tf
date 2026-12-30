# Proxmox PCI resource mappings for the GPUs passed through to k3s-gpu-1.
# Mappings keep host-specific PCI paths out of nodes.tf and let the
# unprivileged tofu@pve user attach them (via Mapping.Use) instead of root@pam.
#
# Omitting the function (`.0`) maps the whole PCI device — VGA and HDMI audio
# together — using the first function's IDs, as Proxmox expects for full-card
# passthrough.

resource "proxmox_hardware_mapping_pci" "titan_x" {
  name    = "titan-x"
  comment = "NVIDIA TITAN X (Pascal, 12GB) in the CPU PCIe x16 slot"

  map = [
    {
      node         = local.proxmox_node
      path         = "0000:01:00"
      id           = "10de:1b00"
      subsystem_id = "10de:119a"
      iommu_group  = 17
      comment      = "GP102 [TITAN X Pascal] + HDMI audio"
    },
  ]
}

resource "proxmox_hardware_mapping_pci" "gtx_1080" {
  name    = "gtx-1080"
  comment = "NVIDIA GeForce GTX 1080 (8GB) in chipset PCIe x4 slot"

  map = [
    {
      node         = local.proxmox_node
      path         = "0000:05:00"
      id           = "10de:1b80"
      subsystem_id = "1458:3702"
      iommu_group  = 19
      comment      = "GP104 [GeForce GTX 1080] + HDMI audio"
    },
  ]
}
