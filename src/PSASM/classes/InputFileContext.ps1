class InputFileContext {
    static [int]$NextId = 0
    # Text to use instead of a file's content on disk, by full path (e.g. an editor's unsaved changes); see Get-PSASMAnalysis
    static [hashtable]$ContentOverrides = @{}
    [int]   $Id
    [string]$FilePath
    [string]$Content
    [int]   $Index    = 0
    [int]   $Length   = 0

    [int]   $Line     = 1
    [int]   $Column   = 1

    [string]$BaseDir    # Directory relative paths in this file resolve against: the file's own directory (cwd for virtual files)
    [System.Collections.Generic.List[string]]$IncludeDirs = [System.Collections.Generic.List[string]]::new()  # From .incdir, inherited from the including file first
    [bool]$IncludeOnce = $false

    InputFileContext([string]$resolvedPath) {
        $this.Id = [InputFileContext]::NextId++
        $this.FilePath = $resolvedPath
        $this.Content  = if ([InputFileContext]::ContentOverrides.ContainsKey($resolvedPath)) {
            [InputFileContext]::ContentOverrides[$resolvedPath]
        } else {
            Get-Content -LiteralPath $resolvedPath -Raw
        }
		# 					-replace "`r`n", "`n" `
		# 					-replace "`r", "`n" `
		# 					-replace ([char]0x2028), "`n" `
		# 					-replace ([char]0x2029), "`n" `
		# 					-split("`n")
        $this.Length   = $this.Content.Length
        $this.BaseDir  = Split-Path $resolvedPath -Parent
    }

    InputFileContext([string]$filename, [string]$content) {
        $this.Id = [InputFileContext]::NextId++
        $this.FilePath = $filename
        $this.Content  = $content
        $this.Length   = $content.Length
        $this.BaseDir  = (Get-Location).ProviderPath
    }

    hidden [bool] IsEOF() {
        return $this.Index -ge $this.Length
    }

    [char] PeekChar() {
        if ($this.IsEOF()) { return 0 }
        return $this.Content[$this.Index]
    }

    [char] ReadChar() {
        if ($this.Index -ge $this.Length) { return 0 }

        $ch = $this.Content[$this.Index]
        $this.Index++

        $code = [int][char]$ch

        # newline family
        if ($code -eq 10 -or $code -eq 8232 -or $code -eq 8233) {
            $this.Line++
            $this.Column = 1
            return "`n"
        }

        # normal char, incl CR
        $this.Column++
        return $ch
    }

	[void] UnReadChar() {
		if ($this.Index -le 0) { return }

		# Step back one char
		$this.Index--

		$ch = $this.Content[$this.Index]
		$code = [int][char]$ch

		if ($this.Column -eq 1) {
			if ($this.Line -gt 1) {
				$this.Line--
				# ---- Recompute column ----
				$i = $this.Index - 1
				$col = 1
				while ($i -ge 0) {
					$c2 = [int][char]$this.Content[$i]
					if ($c2 -in 10,8232,8233) { break }
					$col++
					$i--
				}
				$this.Column = $col
				return
			}
		}
		$this.Column--
	}

    [void] AddIncludeDir([string]$fullPath) {
        if (-not $this.IncludeDirs.Contains($fullPath)) {
            $this.IncludeDirs.Add($fullPath)
        }
    }

    [void] Close() {
        # nothing to close, file already loaded
    }
}
