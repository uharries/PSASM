<#
	.SYNOPSIS
		Analyzes PSASM source for editors: the symbols it defines, where they are used, its scopes and its errors.

	.DESCRIPTION
		Parses the source and resolves its symbols like Invoke-Assembler, and assembles it to give the symbols their values,
		but writes no files. Errors do not stop the analysis: what was found before the error is still returned,
		with the error in Errors.

		Editors use this for go to definition, find references, rename, hover, outline and completion.

	.PARAMETER SourceFile
		The source file to analyze. Files it includes are analyzed too.

	.PARAMETER Content
		Text to use instead of files' content on disk, keyed by path, e.g. an editor's unsaved changes.

	.EXAMPLE
		Get-PSASMAnalysis -SourceFile .\main.asm

	.EXAMPLE
		Get-PSASMAnalysis -SourceFile .\main.asm -Content @{ '.\main.asm' = $unsavedText }

	.OUTPUTS
		System.Collections.Specialized.OrderedDictionary with:
		  format, version   'psasm-analysis', 1
		  parsed            Whether parsing succeeded (if not, symbols and references after the error are missing)
		  assembled         Whether assembling succeeded (if not, values may be missing)
		  files             Every file read
		  symbols           name, fqName, type, scope, instance, file, line, column, length, value, detail (the defining line); key is "scope:name";
		                    a macro also has parameters: name ($n) and default (null if none)
		  references        Uses of symbols and macros: name, kind, file, line, column, length, scope, target (a symbol's key);
		                    target is null for an undefined name used as an operand (every one, not only the first error's)
		  scopes            id, name, fqName, parentId, file, startLine, startColumn, endLine, endColumn
		  lines             What each source line assembled to, once assembling succeeded: file, line, column, addr,
		                    size, kind (code or data), bytes (the first 8, in hex); a line in a macro or loop appears
		                    once for each time it was assembled
		  errors, warnings  Diagnostic objects
#>
function Get-PSASMAnalysis {
	[CmdletBinding()]
	[OutputType([System.Collections.Specialized.OrderedDictionary])]
	param (
		[Parameter(Mandatory, Position = 0)]
		[string]$SourceFile,

		[hashtable]$Content
	)

	$overrides = @{}
	if ($Content) {
		foreach ($path in $Content.Keys) {
			$overrides[$PSCmdlet.GetUnresolvedProviderPathFromPSPath($path)] = [string]$Content[$path]
		}
	}

	# Named $psasm: directives find the assembler through this variable while assembling
	$psasm = [Assembler]::new()
	$psasm.NoHostOutput = $true
	$previous = [InputFileContext]::ContentOverrides
	[InputFileContext]::ContentOverrides = $overrides
	try {
		$psasm.LoadFile($PSCmdlet.GetUnresolvedProviderPathFromPSPath($SourceFile))
		$psasm.Analyze()
	} finally {
		[InputFileContext]::ContentOverrides = $previous
	}
}
