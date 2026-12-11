# During an assembly, warnings written by the source's PowerShell become diagnostics with a source location
# (reported once, from the last pass) instead of host output. Outside an assembly it is the normal cmdlet.
function Write-Warning {
	[CmdletBinding()]
	param(
		[Parameter(Mandatory, Position = 0, ValueFromPipeline)]
		[AllowEmptyString()]
		[Alias('Msg')]
		[string]$Message
	)
	process {
		if ($psasm -is [Assembler]) {
			$psasm.AddWarning($Message, $MyInvocation)
		} else {
			Microsoft.PowerShell.Utility\Write-Warning -Message $Message
		}
	}
}
