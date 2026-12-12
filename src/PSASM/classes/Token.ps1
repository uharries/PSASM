class Token {
	[TokenType]$Type
	[string]$Value
	[SourceExtent]$Extent
	# No constructors on purpose: with one, PowerShell runs it as script, and [Token]::new() costs 5-10 times more
	# (this is made thousands of times per pass). Create it with [Token]::new() and set the fields.
}
