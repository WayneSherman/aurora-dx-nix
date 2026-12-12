# Compare two raw OCI image manifests. Layer compression may change digests.
def valid:
  .schemaVersion == 2
  and (.mediaType == null or .mediaType == "application/vnd.oci.image.manifest.v1+json")
  and .config.mediaType == "application/vnd.oci.image.config.v1+json"
  and (.config.digest | type == "string" and test("^sha256:[0-9a-f]{64}$"))
  and (.layers | type == "array" and length > 0);
def components: [.layers[] | (.annotations // {}) | with_entries(select(.key | startswith("org.chunkah.")))];
def identity: {config: .config.digest, annotations: (.annotations // {}), layer_count: (.layers | length)};
.[0] as $local | .[1] as $remote |
if ($local | valid | not) or ($remote | valid | not)
   or ($local | any(.layers[]; (.annotations["org.chunkah.component"] // "") | type == "string" and length > 0) | not)
   or ($local | identity) != ($remote | identity) then "unexpected"
elif ($local | components) == ($remote | components) then "match"
else "loss" end
