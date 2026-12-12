function .fill {
	[PSASM()] param (
		[int]$count,
		[scriptblock]$data,
		[string]$InvocationFile,
		[int]$InvocationLine,
		[int]$InvocationColumn
	)

	if ($count -gt 0) {
		# .ForEach() rather than ForEach-Object: the same, without the cost of a pipeline per item
		.byte -Values (0..($count-1)).ForEach($data) -InvocationFile $InvocationFile -InvocationLine $InvocationLine -InvocationColumn $InvocationColumn
	}
}
