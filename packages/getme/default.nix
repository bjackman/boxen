{
  buildGoModule,
  lib,
  src,
}:
let
  d = src.lastModifiedDate;
  date = "${lib.substring 0 4 d}-${lib.substring 4 2 d}-${lib.substring 6 2 d}";
in
buildGoModule (finalAttrs: {
  pname = "getme";
  version = "0-unstable-${date}-g${src.shortRev}";

  inherit src;
  # Kept up to date by update-deps.
  vendorHash = "sha256-I4wKxux8HLBRvuM0+ah/ZaHhwK7srsWEpcA1PVwvH28=";

  env.CGO_ENABLED = 0;
  ldflags = [
    "-s"
    "-w"
    # Browsers cache assets by this, so it has to change whenever they do.
    "-X main.version=${finalAttrs.version}"
  ];

  meta = {
    description = "Self-hosted household shopping list";
    homepage = "https://github.com/tylxr59/getme";
    license = lib.licenses.mit;
    mainProgram = "getme";
  };
})
