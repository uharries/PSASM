class AssemblyLine {
	[string]$segmentName
	[UInt16]$addr
	[byte[]]$bytes
	[int]$lineNumber
	[int]$charPosition
	[string]$asmLineText
	[string]$psLineText
	[string]$fileName
	[int]$relOffset		# Segment-relative offset at emit time (Segment.relativePC), resolved to final addresses after layout
	[string]$kind		# 'code' | 'data'

	# No constructors on purpose: with one, PowerShell runs it as script, and [AssemblyLine]::new() costs 5-10 times more
	# (this is made thousands of times per pass). Create it with [AssemblyLine]::new() and set the fields.
}
