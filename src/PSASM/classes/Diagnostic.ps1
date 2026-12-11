# An error or warning, with the place in the source it refers to.
# Line and Column are 1-based. Line 0 means the problem has no source location (e.g. segment layout).
# Length 0 means the length is unknown.
class Diagnostic {
	[string]$Severity	# 'error' or 'warning'
	[string]$Message
	[string]$File
	[int]$Line
	[int]$Column
	[int]$Length

	Diagnostic() {}

	Diagnostic([string]$severity, [string]$message) {
		$this.Severity = $severity
		$this.Message = $message
	}

	# file:line:column: severity: message, the format compilers use; terminals and VS Code problem matchers understand it
	[string] ToString() {
		$location = if ($this.Line -gt 0) { "$($this.File):$($this.Line):$([Math]::Max(1, $this.Column))" } elseif ($this.File) { $this.File } else { 'psasm' }
		return "${location}: $($this.Severity): $($this.Message)"
	}
}
