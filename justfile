# Run `just` to list recipes, `just zip` to build a release.

addon   := "SimpleDPS"
version := `sed -n 's/^## AddonVersion:[[:space:]]*//p' SimpleDPS.txt | tr -d '\r'`
out     := "dist/" + addon + "-" + version + ".zip"

default:
    @just --list

# Build dist/SimpleDPS-<version>.zip from the last commit
zip:
    @test -z "$(git status --porcelain)" || echo "warning: uncommitted changes are NOT included (zip is built from HEAD)" >&2
    @mkdir -p dist
    git archive --format=zip --prefix={{addon}}/ -o {{out}} HEAD
    @echo "Built {{out}}"

# Show the files that will go into the zip
files:
    @git archive --format=tar HEAD | tar -t

# Delete built zips
clean:
    rm -rf dist
