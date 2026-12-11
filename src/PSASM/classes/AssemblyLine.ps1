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

	AssemblyLine([string]$segmentName, [UInt16]$addr, [byte[]]$bytes, [int]$lineNumber, [int]$charPosition, [string]$asmLineText, [string]$psLineText, [string]$fileName) {
		$this.segmentName = $segmentName;
		$this.addr = $addr;
		$this.bytes = $bytes;
		$this.lineNumber = $lineNumber;
		$this.charPosition = $charPosition;
		$this.asmLineText = $asmLineText;
		$this.psLineText = $psLineText;
		$this.fileName = $fileName;
	}

	AssemblyLine([string]$segmentName, [UInt16]$addr, [int]$relOffset, [string]$kind, [byte[]]$bytes, [int]$lineNumber, [int]$charPosition, [string]$asmLineText, [string]$psLineText, [string]$fileName) {
		$this.segmentName = $segmentName;
		$this.addr = $addr;
		$this.relOffset = $relOffset;
		$this.kind = $kind;
		$this.bytes = $bytes;
		$this.lineNumber = $lineNumber;
		$this.charPosition = $charPosition;
		$this.asmLineText = $asmLineText;
		$this.psLineText = $psLineText;
		$this.fileName = $fileName;
	}
}
