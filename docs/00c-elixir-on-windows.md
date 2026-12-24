# Elixir on Windows

There are two ways to follow this series on Windows:

| | WSL2 (recommended) | Native Windows |
| --- | --- | --- |
| What it is | Ubuntu Linux running inside Windows | Elixir installed like any other Windows program |
| Commands in the lessons | Work as written | A few need changing |
| Later lessons | Same as on Linux | Lesson 12 is likely to need Microsoft's C++ build tools |
| Choose it if | You have no strong preference | You cannot use WSL, or want to stay in PowerShell |

The commands in this series are tested on Linux. They have not been tested on
native Windows, so please
[open an issue](https://github.com/ephbaum/elxrBB-tutorial/issues) if one fails.

## WSL2

You need Windows 11, or Windows 10 version 2004 or later.

1. Right-click PowerShell, choose **Run as administrator**, and run:

   ```powershell
   wsl --install
   ```

2. Restart your computer, then open **Ubuntu** from the Start menu. It asks you to
   create a Linux username and password. They do not have to match your Windows
   ones.

3. From here on, type every command in the Ubuntu terminal. Follow the Ubuntu
   instructions in [lesson 1](01-a-project-a-module-a-test.md).

Microsoft's [WSL installation guide](https://learn.microsoft.com/en-us/windows/wsl/install)
covers older versions of Windows and problems with the install.

**Keep the project in your Linux home directory**, for example `~/elxrbb`. Your
Windows drive is visible at `/mnt/c`, but working there from Linux is
[much slower](https://learn.microsoft.com/en-us/windows/wsl/setup/environment).
To see the Linux files in File Explorer, run `explorer.exe .` in the project.

**Your editor stays in Windows.** With VS Code, install Microsoft's WSL extension,
then run `code .` in the project directory from the Ubuntu terminal.

## Native Windows

In PowerShell, use the Windows version of the
[official install script](https://elixir-lang.org/install/):

```powershell
curl.exe -fsSO https://elixir-lang.org/install.bat
.\install.bat elixir@1.20.5 otp@29.2.1
```

It finishes by printing two `$env:PATH = …` lines for PowerShell. They apply only to the terminal
you run them in. To keep them, add both folders to `Path` under **Edit environment
variables for your account** in Windows settings, then open a new terminal.

These are the differences to watch for in the lessons:

| In the lesson | In PowerShell | Why |
| --- | --- | --- |
| `iex -S mix` | `iex.bat -S mix` | PowerShell already uses `iex` as a short name for `Invoke-Expression` |
| `rm one.ex two.ex` | `rm one.ex, two.ex` | PowerShell separates file names with commas |
| `mix check` says that files are not formatted | Run `mix format`, then try again | Windows editors and Git may end lines with CRLF, and Elixir's formatter expects LF |

Now go to [lesson 1](01-a-project-a-module-a-test.md) and start at "Create the
project".
