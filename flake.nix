{
  description = "Blood Launcher, a keyboard launcher for macOS written in Blood";

  inputs.blood.url = "git+ssh://git@github.com/davidpdrsn/blood-flake";

  outputs = { blood, ... }: { inherit (blood) devShells; };
}
