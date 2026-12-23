use "collections"
use "files"

use @fork[I32]() if posix
use @execve[I32](path: Pointer[U8] tag, argp: Pointer[Pointer[U8] tag] tag, envp: Pointer[Pointer[U8] tag] tag) if posix
use @waitpid[I32](pid: I32, stat_loc: Pointer[I32] tag, opts: I32) if posix
use @_exit[None](status: I32) if posix

actor _InteractiveShellRunner
  """
  Forks an interactive child shell with `back` and `pc` commands wired to return to `CoderCLI`.
  """
  new create(cli: CoderCLI, auth: AmbientAuth, shell_bin: String, env_vars: Array[String] val) =>
    """
    Spawn an interactive shell with temporary init scripts defining `back` and `pc`.
    """
    ifdef posix then
      let file_auth = FileAuth(auth)
      var rc_dir: (FilePath | None) = None
      var exec_bin = shell_bin
      let args = Array[String]
      let child_env = Array[String]

      for v in env_vars.values() do
        child_env.push(v)
      end

      try
        let tmp = FilePath.mkdtemp(file_auth, "ponycoder_sh_")?
        rc_dir = tmp

        if shell_bin.contains("zsh") then
          let zshrc = tmp.join(".zshrc")?
          match CreateFile(zshrc)
          | let f: File =>
            f.write("[ -f \"$HOME/.zshrc\" ] && source \"$HOME/.zshrc\"\nback() { builtin exit; }\npc() { builtin exit; }\n")
            f.dispose()
          end
          child_env.push("ZDOTDIR=" + tmp.path)
          args.push(shell_bin)
          args.push("-i")
        else
          let bash_bin = FilePath(file_auth, "/bin/bash")
          let rcfile = tmp.join("bashrc")?
          match CreateFile(rcfile)
          | let f: File =>
            f.write("[ -f \"$HOME/.bashrc\" ] && source \"$HOME/.bashrc\"\nback() { builtin exit; }\npc() { builtin exit; }\n")
            f.dispose()
          end
          if bash_bin.exists() then
            exec_bin = "/bin/bash"
            args.push("/bin/bash")
            args.push("--rcfile")
            args.push(rcfile.path)
            args.push("-i")
          else
            args.push(shell_bin)
            args.push("-i")
          end
        end
      else
        args.push(shell_bin)
        args.push("-i")
      end

      let argv = Array[Pointer[U8] tag](args.size() + 1)
      for a in args.values() do
        argv.push(a.cstring())
      end
      argv.push(Pointer[U8])

      let envp = Array[Pointer[U8] tag](child_env.size() + 1)
      for v in child_env.values() do
        envp.push(v.cstring())
      end
      envp.push(Pointer[U8])

      let pid = @fork()
      if pid == 0 then
        @execve(exec_bin.cstring(), argv.cpointer(), envp.cpointer())
        @_exit(127)
      elseif pid > 0 then
        var status: I32 = 0
        @waitpid(pid, addressof status, 0)
      end

      match rc_dir
      | let d: FilePath => d.remove()
      end
    end
    cli.on_shell_returned()
