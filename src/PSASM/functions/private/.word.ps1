function .word {
	[Alias('dc.w')]
	[PSASM()] param (
		[Parameter(Mandatory)]
		[object[]]$values,

		[string]$InvocationFile,
		[int]$InvocationLine,
		[int]$InvocationColumn
	)

	$normalized = foreach ($v in $values) {
		if ($v -isnot [Undefined]) {
			$psasm.CheckRange($v, -32768, 0xffff, "Value {0} does not fit in a word", $InvocationFile, $InvocationLine, $InvocationColumn)
		}
		$v -is [Undefined] ? [UInt16]0 : [UInt16]($v -band 0xffff)
	}

	$psasm.DataAdd($normalized, $InvocationFile, $InvocationLine, $InvocationColumn)
}
