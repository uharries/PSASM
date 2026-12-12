function .byte {
	[Alias('dc.b')]
	[PSASM()] param (
		[Parameter(Mandatory)]
		[object[]]$values,

		[string]$InvocationFile,
		[int]$InvocationLine,
		[int]$InvocationColumn
	)

	$normalized = foreach ($v in $values) {
		# Quick ways out for what is already in range (CheckRange would let them through), e.g. 8000 bytes of a bitmap
		if ($v -is [byte]) { $v; continue }
		if ($v -is [int] -and $v -ge -128 -and $v -le 255) { [byte]($v -band 0xff); continue }
		if ($v -isnot [Undefined]) {
			$psasm.CheckRange($v, -128, 255, "Value {0} does not fit in a byte (use < or > for its low or high byte)", $InvocationFile, $InvocationLine, $InvocationColumn)
		}
		$v -is [Undefined] ? [byte]0 : [byte]($v -band 0xff)
	}
	$psasm.DataAdd($normalized, $InvocationFile, $InvocationLine, $InvocationColumn)
}
