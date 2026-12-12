class InputFileStack {
	[System.Collections.Generic.List[InputFileContext]]$AllContexts
	[System.Collections.Generic.Stack[Object]]$Stack
	[System.Collections.Generic.HashSet[string]]$IncludeOnceFiles
	[InputFileContext]$Current	# The top of Stack ($null when empty), kept so the tokenizer needn't call Stack.Peek() for every character

	InputFileStack() {
		$this.AllContexts = [System.Collections.Generic.List[InputFileContext]]::new()
		$this.Stack = [System.Collections.Generic.Stack[InputFileContext]]::new()
		$this.IncludeOnceFiles = [System.Collections.Generic.HashSet[string]]::new()
		[InputFileContext]::NextId = 0
	}

	[bool] IsRootedPath([string]$path) {
		# Doing this with native PS and/or .net methods is surprisingly hard.
		# So we use a regex to cover common absolute path formats on Windows and Unix.
		# Path may still contain relative components like .. or . after this check.
		# Regex explanation:
		# ^ / $							- anchors whole string.
		# /.*							- Unix absolute paths.
		# [A-Za-z]:[\\/].*				- Windows drive letter C:\... or D:/....
		# \\\\\?\\.* and \\\\\.\\.*		- \\?\... and \\.\... extended/device forms.
		# \\\\[^\\\/]+[\\/][^\\\/]+.*	- UNC root \\server\share\....
		# [^\\\/:\s]+:[\\/]?.*			- PowerShell/PSDrive and provider-style drive names: one-or-more chars that are not backslash/slash/colon/space, then :, optionally a \ or /, then anything. This covers Env:, Env:\Path, HKLM:\Software, MyDrive:\folder.
		return $path -match '^(?:/.*|[A-Za-z]:[\\/].*|\\\\\?\\.*|\\\\\.\\.*|\\\\[^\\\/]+[\\/][^\\\/]+.*|[^\\\/:\s]+:[\\/]?.*)$'
	}

	[void] PushFile([string]$path) {
		# Resolve the path to a full path
		$resolved = $this.ResolvePath($path)

		# Detect circular include
		$stackArray = $this.Stack.ToArray()
		[Array]::Reverse($stackArray)  # root -> current

		$firstOccurrence = $null
		$parentFile = $null

		for ($j = 0; $j -lt $stackArray.Count; $j++) {
			if ($stackArray[$j].FilePath -eq $resolved) {
				$firstOccurrence = $stackArray[$j].FilePath
				$parentFile = if ($j -eq 0) { $null } else { $stackArray[$j - 1].FilePath }
				break
			}
		}

		if ($firstOccurrence) {
			$parentMsg = if ($parentFile) { " was already included at '$parentFile'" } else { " was already included" }
			$chain = ($stackArray | ForEach-Object FilePath) + $resolved -join " -> "
			throw "Circular include detected: '$resolved'$parentMsg. Chain: $chain"
		}

		# Check for include-once
		if ($this.IncludeOnceFiles.Contains($resolved)) {
			return  # silently skip re-inclusion
		}

		$ctx = [InputFileContext]::new($resolved)
		# Include directories are inherited by included files
		if ($this.Stack.Count -gt 0) {
			foreach ($dir in $this.Stack.Peek().IncludeDirs) {
				$ctx.AddIncludeDir($dir)
			}
		}
		$this.AllContexts.Add($ctx)
		$this.Stack.Push($ctx)
		$this.Current = $ctx
	}


	[void] PushVirtualFile([string]$filename, [string]$content) {
		$ctx = [InputFileContext]::new($filename, $content)
		$this.AllContexts.Add($ctx)
		$this.Stack.Push($ctx)
		$this.Current = $ctx
	}

	[void] PopFile() {
		if ($this.Stack.Count -gt 0) {
			$ctx = $this.Stack.Pop()
			$ctx.Close()
			$this.Current = $this.Stack.Count -gt 0 ? $this.Stack.Peek() : $null
		}
	}

	[char] PeekChar() {
		while ($this.Stack.Count -gt 0) {
			$ctx = $this.Stack.Peek()
			$char = $ctx.PeekChar()
			if ($char -ne 0) { return $char }
			else { $this.PopFile() }
		}
		return 0
	}

	[char] ReadChar() {
		while ($this.Stack.Count -gt 0) {
			$ctx = $this.Stack.Peek()
			$char = $ctx.ReadChar()
			if ($char -ne 0) { return $char }
			else { $this.PopFile() }
		}
		return 0
	}

	[void] UnReadChar() {
		if ($this.Stack.Count -gt 0) {
			$ctx = $this.Stack.Peek()
			$ctx.UnReadChar()
		}
	}

	[object] CurrentContext() {
		if ($this.Stack.Count -eq 0) { return $null }
		$ctx = $this.Stack.Peek()
		return @{ File=$ctx.FilePath; Id=$ctx.Id; Line=$ctx.Line; Column=$ctx.Column }
	}

	# Adds an include directory to the current file. A relative path is relative to the current file's directory.
	[void] AddIncludeDir([string]$path) {
		if ($this.Stack.Count -eq 0) { throw "No active file context" }
		$ctx = $this.Stack.Peek()
		$candidate = $this.IsRootedPath($path) ? $path : (Join-Path -Path $ctx.BaseDir -ChildPath $path)
		if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
			throw "Include directory not found: '$path' (in '$($ctx.FilePath)')"
		}
		$ctx.AddIncludeDir((Resolve-Path -LiteralPath $candidate).ProviderPath)
	}

	# Resolves an include path:
	#  - rooted paths, and files given on the command line (no current file), as-is / against the current location
	#  - './x' and '../x' against the including file's directory only
	#  - 'x' against the including file's directory, then its include directories (.incdir, including inherited ones)
	[string] ResolvePath([string]$path) {
		if ($this.IsRootedPath($path) -or $this.Stack.Count -eq 0) {
			# To support PSDrive and provider paths, we use ProviderPath here
			return (Resolve-Path $path).ProviderPath
		}

		$ctx = $this.Stack.Peek()
		$searchDirs = @($ctx.BaseDir)
		if ($path -notmatch '^(?:\.\.[\\/]|\.?[\\/]).*') {
			$searchDirs += $ctx.IncludeDirs
		}
		foreach ($dir in $searchDirs) {
			$candidate = Join-Path -Path $dir -ChildPath $path
			if (Test-Path -LiteralPath $candidate -PathType Leaf) {
				return (Resolve-Path -LiteralPath $candidate).ProviderPath
			}
		}

		throw "Include file not found: '$path' (in '$($ctx.FilePath)'; searched: $(($searchDirs | ForEach-Object { "'$_'" }) -join ', '))"
	}

	[void] MarkCurrentFileIncludeOnce() {
		if ($this.Stack.Count -eq 0) { return }
		$ctx = $this.Stack.Peek()
		[void]$this.IncludeOnceFiles.Add($ctx.FilePath)
	}

	[void] Dispose() {
		while ($this.Stack.Count -gt 0) {
			$this.PopFile()
		}
	}
}
