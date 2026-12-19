# Git takes these over the folder it runs in, so ones set in the shell, like by a Git hook, would have
# the tests commit into another repo.
{git_vars, 0} = System.cmd("git", ["rev-parse", "--local-env-vars"])

git_vars
|> String.split()
|> Enum.each(&System.delete_env/1)

ExUnit.start()
