class SourceExtent {
	[int]$FileId
	[string]$Filename
	[int]$Index
	[int]$Line
	[int]$Column
	[int]$Length


	# No constructors on purpose: with one, PowerShell runs it as script, and [SourceExtent]::new() costs 5-10 times more
	# (this is made thousands of times per pass). Create it with [SourceExtent]::new() and set the fields.
}
