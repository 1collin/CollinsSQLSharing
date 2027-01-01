$SourceDirs = @(
    "C:\Temp\MyData\2026-12-08\Log\syshealth",
    "C:\Temp\MyData\2026-12-08\Log\sqldiag"
);
$SqlSrv = "192.168.0.101\SQL2022";
$Db = "DB_Name_Here";
$Schema = "syshealth";
 
[bool]$sqlAuth = $true;
[PSCredential]$credential = $null;


# $WindowStartUTC = [datetime]::ParseExact('2025-05-06 16:30:00', 'yyyy-MM-dd HH:mm:ss', $null);
# $WindowEndUTC = [datetime]::ParseExact('2025-05-06 19:30:00', 'yyyy-MM-dd HH:mm:ss', $null);

# $wt = (Get-ChildItem $SourceDir).LastWriteTimeUtc | Where-Object {$_ -gt $WindowEndUTC} | Measure-Object -Minimum | Select-Object
# $FileNames = ((Get-ChildItem $SourceDir) | Where-Object {$_.LastWriteTimeUtc -ge $WindowStartUTC -and $_.LastWriteTimeUtc -le $wt.Minimum}).FullName

$FileNames = foreach($SourceDir in $SourceDirs)
{
    Get-ChildItem -LiteralPath $SourceDir -File -Filter '*.xel' | Select-Object -ExpandProperty FullName
}

if($sqlAuth)
{
    $credential = Get-Credential -Message "Enter SQL Auth Credentials"
    #$credential = New-Object System.Management.Automation.PSCredential ($username, $securePassword)
}

# ConvertTo-Bool was taken from https://powershellfaqs.com/convert-string-to-boolean-in-powershell/
Function ConvertTo-Bool {
    [CmdletBinding()]
    param(
        [Parameter(Position=0, Mandatory=$true)]
        [string]$Value
    )

    switch -regex ($Value.Trim().ToLower()) {
        '^(1|true|yes|on)$' { return $true }
        '^(0|false|no|off)$' { return $false }
        default { throw "Invalid input: '$Value'. Please use 1/0, true/false, yes/no, or on/off." }
    }
}

Function Get-NestedXeFieldValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [System.Xml.XmlElement]$EventElement,
        [Parameter(Mandatory=$true)]
        [string]$Name
    )

    foreach($dataElement in $EventElement.SelectNodes('./data'))
    {
        if([string]$dataElement.name -eq $Name)
        {
            $valueElement = $dataElement.SelectSingleNode('./value')
            if($null -ne $valueElement)
            {
                return [string]$valueElement.InnerText
            }
            return $null
        }
    }

    return $null
}

Function Get-XmlAttributeValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [System.Xml.XmlElement]$Element,
        [Parameter(Mandatory=$true)]
        [string]$Name
    )

    if($Element.HasAttribute($Name))
    {
        return $Element.GetAttribute($Name)
    }

    return $null
}

#Let's create datatables to hold data until populating into SQL Server
$Tables = [System.Collections.Generic.List[System.Data.DataTable]]::new()

#IO Subsystem has 2 distinct sections: Summary Stats and Pending Requests
$IOStatsTable = New-Object system.Data.DataTable 'IOSubsystemStats';
$IOCol = New-Object system.Data.DataColumn timestamp,([datetime]); $IOStatsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn ioLatchTimeouts,([int]); $IOStatsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn intervalLongIos,([int]); $IOStatsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn totalLongIos,([long]); $IOStatsTable.columns.add($IOCol);

$Tables.Add($IOStatsTable);

$IOPendingReqsTable = New-Object system.Data.DataTable 'IOSubsystemPendingRequests';
$IOCol = New-Object system.Data.DataColumn timestamp,([datetime]); $IOPendingReqsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn duration,([long]); $IOPendingReqsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn filePath,([string]); $IOPendingReqsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn offset,([long]); $IOPendingReqsTable.columns.add($IOCol);
$IOCol = New-Object system.Data.DataColumn handle,([string]); $IOPendingReqsTable.columns.add($IOCol);

$Tables.Add($IOPendingReqsTable);

#Query Processing has 4 distinct sections: Summary Stats, Waits, CPU-intesive Requests and Blocking Chain. Each needs own table.
$QPStatsTable = New-Object system.Data.DataTable 'QueryProcessingStats';
$QPCol = New-Object system.Data.DataColumn timestamp,([datetime]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn maxWorkers,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn workersIdle,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn workersCreated,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn tasksCompletedWithinInterval,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn pendingTasks,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn oldestPendingTaskWaitingTime,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn hasUnresolvableDeadlockOccurred,([bool]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn hasDeadlockedSchedulersOccurred,([int]); $QPStatsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn trackingNonYieldingScheduler,([string]); $QPStatsTable.columns.add($QPCol);

$Tables.Add($QPStatsTable);

$QPCpuIntReqsTable = New-Object system.Data.DataTable 'QueryProcessingCpuIntensiveRequests';
$QPCol = New-Object system.Data.DataColumn timestamp,([datetime]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn sessionId,([int]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn requestId,([int]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn command,([string]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn taskAddress,([string]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn cpuUtilization,([int]); $QPCpuIntReqsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn cpuTimeMs,([int]); $QPCpuIntReqsTable.columns.add($QPCol);

$Tables.Add($QPCpuIntReqsTable);

$QPWaitsTable = New-Object system.Data.DataTable 'QueryProcessingWaits';
$QPCol = New-Object system.Data.DataColumn timestamp,([datetime]); $QPWaitsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn isPreemptive,([bool]); $QPWaitsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn waitType,([string]); $QPWaitsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn waits,([long]); $QPWaitsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn averageWaitTime,([int]); $QPWaitsTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn maxWaitTime,([long]); $QPWaitsTable.columns.add($QPCol);

$Tables.Add($QPWaitsTable);

#QP Blocked Process report section
$QPBlockingTable = New-Object system.Data.DataTable 'QueryProcessingBlocking';

$QPCol = New-Object system.Data.DataColumn timestamp,([datetime]); $QPBlockingTable.columns.add($QPCol);

$QPCol = New-Object system.Data.DataColumn blockedassociatedObjectId,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedclientapp,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedclientoption1,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedclientoption2,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedcurrentdb,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedcurrentdbname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedecid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedexecutionStack,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedfileid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedhobtid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedhostname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedhostpid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedid,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedindexname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedinputbuf,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedisolationlevel,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedkpid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlastattention,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlastbatchcompleted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlastbatchstarted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlasttranstarted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlockMode,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlockTimeout,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedloginname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedlogused,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedobjectname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedobjid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedownerId,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedpageid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedpriority,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedprocess,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedprocname,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedqueryhash,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedqueryplanhash,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedrequestType,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedsbid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedschedulerid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedspid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedsqlhandle,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedstatus,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedstmtend,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedstmtstart,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedtaskpriority,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedtrancount,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedtransactionID,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedtransactionname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedwaitresource,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedwaittime,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedWaitType,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedxactid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockedXDES,([string]); $QPBlockingTable.columns.add($QPCol);

$QPCol = New-Object system.Data.DataColumn blockerassociatedObjectId,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerclientapp,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerclientoption1,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerclientoption2,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockercurrentdb,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockercurrentdbname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerecid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerexecutionStack,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerfileid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerhobtid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerhostname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerhostpid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerid,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerindexname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerinputbuf,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerisolationlevel,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerkpid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlastattention,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlastbatchcompleted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlastbatchstarted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlasttranstarted,([datetime]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlockMode,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlockTimeout,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerloginname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerlogused,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerobjectname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerobjid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerownerId,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerpageid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerpriority,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerprocess,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerprocname,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerqueryhash,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerqueryplanhash,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerrequestType,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockersbid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerschedulerid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerspid,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockersqlhandle,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerstatus,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerstmtend,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerstmtstart,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockertaskpriority,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockertrancount,([int]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockertransactionID,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockertransactionname,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerwaitresource,([string]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerwaittime,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerWaitType,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerxactid,([long]); $QPBlockingTable.columns.add($QPCol);
$QPCol = New-Object system.Data.DataColumn blockerXDES,([string]); $QPBlockingTable.columns.add($QPCol);

$Tables.Add($QPBlockingTable);

#Resource has 2 distinct sections: Summary Stats and Memory Report
$ResStatsTable = New-Object system.Data.DataTable 'ResourceStats';
$ResCol = New-Object system.Data.DataColumn timestamp,([datetime]); $ResStatsTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn lastNotification,([string]); $ResStatsTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn outOfMemoryExceptions,([int]); $ResStatsTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn isAnyPoolOutOfMemory,([bool]); $ResStatsTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn processOutOfMemoryPeriod,([long]); $ResStatsTable.columns.add($ResCol);

$Tables.Add($ResStatsTable);

$ResMemReportTable = New-Object system.Data.DataTable 'ResourceMemoryReport';
$ResCol = New-Object system.Data.DataColumn timestamp,([datetime]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn AvailablePhysicalMemory,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn AvailableVirtualMemory,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn AvailablePagingFile,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn WorkingSet,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PercentofCommittedMemoryinWS,([int]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PageFaults,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn Systemphysicalmemoryhigh,([bool]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn Systemphysicalmemorylow,([bool]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn Processphysicalmemorylow,([bool]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn Processvirtualmemorylow,([bool]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn VMReserved,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn VMCommitted,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn LockedPagesAllocated,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn LargePagesAllocated,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn EmergencyMemory,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn EmergencyMemoryinUse,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn TargetCommitted,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn CurrentCommitted,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PagesAllocated,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PagesReserved,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PagesFree,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PagesInUse,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn PageAllocPotential,([long]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn NUMAGrowthPhase,([int]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn LastOOMFactor,([int]); $ResMemReportTable.columns.add($ResCol);
$ResCol = New-Object system.Data.DataColumn LastOSError,([long]); $ResMemReportTable.columns.add($ResCol);

$Tables.Add($ResMemReportTable);


#Single section in the system component
$SysTable = New-Object system.Data.DataTable 'System';
$SysCol = New-Object system.Data.DataColumn timestamp,([datetime]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn spinlockBackoffs,([long]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn sickSpinlockType,([string]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn sickSpinlockTypeAfterAv,([string]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn latchWarnings,([long]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn isAccessViolationOccurred,([bool]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn writeAccessViolationCount,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn totalDumpRequests,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn intervalDumpRequests,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn nonYieldingTasksReported,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn pageFaults,([long]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn systemCpuUtilization,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn sqlCpuUtilization,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn BadPagesDetected,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn BadPagesFixed,([int]); $SysTable.columns.add($SysCol);
$SysCol = New-Object system.Data.DataColumn LastBadPageAddress,([string]); $SysTable.columns.add($SysCol);

$Tables.Add($SysTable);

$WaitTable = New-Object system.Data.DataTable 'WaitInfo';
$WaitCol = New-Object system.Data.DataColumn timestamp,([datetime]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn wait_type,([string]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn duration,([long]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn signal_duration,([long]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn wait_resource,([string]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn session_id,([int]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn opcode,([string]); $WaitTable.columns.add($WaitCol);
$WaitCol = New-Object system.Data.DataColumn callstack_rva,([string]); $WaitTable.columns.add($WaitCol);

$Tables.Add($WaitTable);

$SchedulerMonitorTable = New-Object system.Data.DataTable 'SchedulerMonitorSystemHealthRingBuffer';
$SchedulerMonitorCol = New-Object system.Data.DataColumn call_stack,([string]); $SchedulerMonitorCol.MaxLength = 8000; $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn id,([int]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn kernel_mode_time,([long]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn memory_utilization,([int16]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn page_faults,([int]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn process_utilization,([int16]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn system_idle,([int16]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn timestamp,([long]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn user_mode_time,([long]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);
$SchedulerMonitorCol = New-Object system.Data.DataColumn working_set_delta,([long]); $SchedulerMonitorTable.columns.add($SchedulerMonitorCol);

$Tables.Add($SchedulerMonitorTable);

$ConnectivityTable = New-Object system.Data.DataTable 'ConnectivityRingBuffer';
$ConnectivityCol = New-Object system.Data.DataColumn call_stack,([string]); $ConnectivityCol.MaxLength = 8000; $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn connection_id,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn connection_peer_id,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn exec_classifier_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn find_login_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn id,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn is_client,([bool]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn local_host,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn local_port,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn login_task_enqueued_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn login_trigger_and_resource_governor_processing_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn logon_triggers_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn network_reads_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn network_writes_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn os_error,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn remote_host,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn remote_port,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn session_id,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn session_recover_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sni_consumer_error,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sni_error,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sni_provider,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn source,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn ssl_enqueue_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn ssl_net_reads_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn ssl_net_writes_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn ssl_processing_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn ssl_secure_calls_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sspi_enqueue_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sspi_net_reads_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sspi_net_writes_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sspi_processing_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn sspi_secure_calls_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn state,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn tds_flags,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn tds_input_buffer_bytes,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn tds_input_buffer_error,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn tds_output_buffer_error,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn timestamp,([long]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn total_login_time_ms,([int]); $ConnectivityTable.columns.add($ConnectivityCol);
$ConnectivityCol = New-Object system.Data.DataColumn type,([string]); $ConnectivityTable.columns.add($ConnectivityCol);
$Tables.Add($ConnectivityTable);

$ErrorReportedTable = New-Object system.Data.DataTable 'ErrorReported';
$ErrorCol = New-Object system.Data.DataColumn timestamp,([datetime]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn category,([string]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn destination,([string]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn error_number,([int]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn is_intercepted,([bool]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn message,([string]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn severity,([int]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn state,([int]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn user_defined,([bool]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn callstack,([string]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn database_id,([int]); $ErrorReportedTable.columns.add($ErrorCol);
$ErrorCol = New-Object system.Data.DataColumn session_id,([int]); $ErrorReportedTable.columns.add($ErrorCol);
$Tables.Add($ErrorReportedTable);

$SecurityErrorTable = New-Object system.Data.DataTable 'SecurityErrorRingBuffer';
$SecurityCol = New-Object system.Data.DataColumn api_name,([string]); $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn call_stack,([string]); $SecurityCol.MaxLength = 8000; $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn calling_api_name,([string]); $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn error_code,([int]); $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn id,([int]); $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn session_id,([int]); $SecurityErrorTable.columns.add($SecurityCol);
$SecurityCol = New-Object system.Data.DataColumn timestamp,([long]); $SecurityErrorTable.columns.add($SecurityCol);
$Tables.Add($SecurityErrorTable);

$XmlDeadlockReportTable = New-Object system.Data.DataTable 'XmlDeadlockReport';
$DeadlockCol = New-Object system.Data.DataColumn timestamp,([datetime]); $XmlDeadlockReportTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn victim_process_ids,([string]); $XmlDeadlockReportTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn process_count,([int]); $XmlDeadlockReportTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn resource_count,([int]); $XmlDeadlockReportTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn xml_report,([string]); $XmlDeadlockReportTable.columns.add($DeadlockCol);
$Tables.Add($XmlDeadlockReportTable);

$XmlDeadlockProcessTable = New-Object system.Data.DataTable 'XmlDeadlockProcess';
$DeadlockCol = New-Object system.Data.DataColumn timestamp,([datetime]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn is_victim,([bool]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn process_id,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn taskpriority,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn logused,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn waitresource,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn waittime,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn ownerId,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn transactionname,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lasttranstarted,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn XDES,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lockMode,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn schedulerid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn kpid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn status,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn spid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn sbid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn ecid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn priority,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn trancount,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lastbatchstarted,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lastbatchcompleted,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lastattention,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn clientapp,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn hostname,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn hostpid,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn loginname,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn isolationlevel,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn xactid,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn currentdb,([int]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn currentdbname,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn lockTimeout,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn clientoption1,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn clientoption2,([long]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn execution_stack,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn inputbuf,([string]); $XmlDeadlockProcessTable.columns.add($DeadlockCol);
$Tables.Add($XmlDeadlockProcessTable);

$XmlDeadlockResourceTable = New-Object system.Data.DataTable 'XmlDeadlockResource';
$DeadlockCol = New-Object system.Data.DataColumn timestamp,([datetime]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn resource_type,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn resource_id,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn hobtid,([long]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn dbid,([int]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn objectname,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn indexname,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn id,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn mode,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn associatedObjectId,([long]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn owner_process_ids,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn waiter_process_ids,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$DeadlockCol = New-Object system.Data.DataColumn resource_xml,([string]); $XmlDeadlockResourceTable.columns.add($DeadlockCol);
$Tables.Add($XmlDeadlockResourceTable);

$AvailabilityGroupTable = New-Object system.Data.DataTable 'AvailabilityGroupHealth';
$AvailabilityCol = New-Object system.Data.DataColumn timestamp,([datetime]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn component,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn component_type,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn creation_time,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn state,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn state_desc,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn instance_name,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn node_name,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn resourceID,([string]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$AvailabilityCol = New-Object system.Data.DataColumn leaseValid,([bool]); $AvailabilityGroupTable.columns.add($AvailabilityCol);
$Tables.Add($AvailabilityGroupTable);

$MemoryBrokerTable = New-Object system.Data.DataTable 'MemoryBrokerRingBuffer';
$MemoryBrokerCol = New-Object system.Data.DataColumn timestamp,([datetime]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn broker,([string]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn call_stack,([string]); $MemoryBrokerCol.MaxLength = 8000; $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn currently_allocated,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn currently_predicated,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn delta_time,([int]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn id,([int]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn memory_ratio,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn new_target,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn notification,([string]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn overall,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn pool_metadata_id,([int]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn previously_allocated,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn rate,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$MemoryBrokerCol = New-Object system.Data.DataColumn ring_timestamp,([long]); $MemoryBrokerTable.columns.add($MemoryBrokerCol);
$Tables.Add($MemoryBrokerTable);

$ResourceMonitorTable = New-Object system.Data.DataTable 'ResourceMonitorRingBuffer';
$ResourceMonitorCol = New-Object system.Data.DataColumn timestamp,([datetime]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn apply_high_pm,([string]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn apply_low_pm,([string]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn available_extended_virtual_address_space_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn available_page_file_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn available_physical_memory_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn available_virtual_address_space_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn awe_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn call_stack,([string]); $ResourceMonitorCol.MaxLength = 8000; $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn committed_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn id,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn is_process_in_job,([bool]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn is_process_physical_memory_low,([bool]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn is_process_virtual_memory_low,([bool]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn is_system_physical_memory_high,([bool]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn is_system_physical_memory_low,([bool]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn job_object_limit_job_mem_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn job_object_limit_process_mem_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn memory_node_id,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn memory_utilization_pct,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn node_id,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn notification,([string]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn pages_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn peak_job_memory_used_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn peak_process_memory_used_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn pool_indicators,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn process_indicators,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn reserved_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn revert_high_pm,([string]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn shared_committed_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn system_indicators,([int]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn target_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn ring_timestamp,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn total_page_file_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn total_physical_memory_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$ResourceMonitorCol = New-Object system.Data.DataColumn total_virtual_address_space_kb,([long]); $ResourceMonitorTable.columns.add($ResourceMonitorCol);
$Tables.Add($ResourceMonitorTable);

foreach($xelfile in $FileNames)
{
    Write-Progress -Activity "Reading in file" -CurrentOperation $xelfile
    $XEFile = Read-SqlXEvent -FileName $xelfile `
    | Where-Object {($_.Name -eq "sp_server_diagnostics_component_result") -or ($_.Name -eq "component_health_result") -or ($_.Name -eq "wait_info") -or ($_.Name -eq "wait_info_external") -or ($_.Name -eq "scheduler_monitor_system_health_ring_buffer_recorded") -or ($_.Name -eq "connectivity_ring_buffer_recorded") -or ($_.Name -eq "error_reported") -or ($_.Name -eq "security_error_ring_buffer_recorded") -or ($_.Name -eq "xml_deadlock_report")}

    Write-Progress -Activity "Reading in file" -CurrentOperation $xelfile -PercentComplete 100 -Completed
    $IOCount = 0; $QPCount = 0; $ResCount = 0; $SysCount = 0; $WaitCount = 0; $SchedulerMonitorCount = 0; $ConnectivityCount = 0; $ErrorReportedCount = 0; $SecurityErrorCount = 0; $XmlDeadlockCount = 0; $AvailabilityGroupCount = 0; $MemoryBrokerCount = 0; $ResourceMonitorCount = 0; $OthCount = 0;
     $entryCount = $XEFile.Count;

     if ($entryCount -lt 1)
        {$entryCount = 1;}

    "Reading in $xelfile complete" | Write-Host 

    "Total entries in file: $entryCount" | Write-Host

    $ctr = 0;
   

    foreach($entry in $XEFile)
    {
        if($ctr % 100 -eq 0)
        {
            Write-Progress -Activity "Processing Entries" -PercentComplete (100*($ctr/$entryCount)) -Status "$([math]::round(100*($ctr/$entryCount),2)) Percent Complete ($ctr/$entryCount)"
        }

        $ctr++;

        $entryTimestampUTC = $entry.Timestamp.ToUniversalTime().DateTime;
        if($entry.Name -eq "scheduler_monitor_system_health_ring_buffer_recorded")
        {
            $schedulerMonitorRow = $SchedulerMonitorTable.NewRow();
            $schedulerMonitorRow.call_stack = $entry.Fields["call_stack"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.id = $entry.Fields["id"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.kernel_mode_time = $entry.Fields["kernel_mode_time"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.memory_utilization = $entry.Fields["memory_utilization"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.page_faults = $entry.Fields["page_faults"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.process_utilization = $entry.Fields["process_utilization"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.system_idle = $entry.Fields["system_idle"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.timestamp = $entry.Fields["timestamp"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.user_mode_time = $entry.Fields["user_mode_time"] ?? [System.DBNull]::Value;
            $schedulerMonitorRow.working_set_delta = $entry.Fields["working_set_delta"] ?? [System.DBNull]::Value;
            $SchedulerMonitorTable.Rows.Add($schedulerMonitorRow);

            $SchedulerMonitorCount++;
        }
        elseif($entry.Name -eq "connectivity_ring_buffer_recorded")
        {
            $connectivityRow = $ConnectivityTable.NewRow();
            $connectivityFields = @('call_stack','exec_classifier_ms','find_login_ms','id','is_client','local_host','local_port','login_task_enqueued_ms','login_trigger_and_resource_governor_processing_ms','logon_triggers_ms','network_reads_ms','network_writes_ms','os_error','remote_host','remote_port','session_id','session_recover_ms','sni_consumer_error','sni_error','sni_provider','source','ssl_enqueue_ms','ssl_net_reads_ms','ssl_net_writes_ms','ssl_processing_ms','ssl_secure_calls_ms','sspi_enqueue_ms','sspi_net_reads_ms','sspi_net_writes_ms','sspi_processing_ms','sspi_secure_calls_ms','state','tds_flags','tds_input_buffer_bytes','tds_input_buffer_error','tds_output_buffer_error','timestamp','total_login_time_ms','type');
            foreach($field in $connectivityFields)
            {
                $connectivityRow[$field] = $entry.Fields[$field] ?? [System.DBNull]::Value;
            }
            $connectivityRow.connection_id = if($null -eq $entry.Fields['connection_id']) {[System.DBNull]::Value} else {$entry.Fields['connection_id'].ToString()};
            $connectivityRow.connection_peer_id = if($null -eq $entry.Fields['connection_peer_id']) {[System.DBNull]::Value} else {$entry.Fields['connection_peer_id'].ToString()};
            $ConnectivityTable.Rows.Add($connectivityRow);
            $ConnectivityCount++;
        }
        elseif($entry.Name -eq "error_reported")
        {
            $errorRow = $ErrorReportedTable.NewRow();
            $errorRow.timestamp = $entryTimestampUTC;
            $errorRow.category = $entry.Fields['category'] ?? [System.DBNull]::Value;
            $errorRow.destination = $entry.Fields['destination'] ?? [System.DBNull]::Value;
            $errorRow.error_number = $entry.Fields['error_number'] ?? [System.DBNull]::Value;
            $errorRow.is_intercepted = $entry.Fields['is_intercepted'] ?? [System.DBNull]::Value;
            $errorRow.message = $entry.Fields['message'] ?? [System.DBNull]::Value;
            $errorRow.severity = $entry.Fields['severity'] ?? [System.DBNull]::Value;
            $errorRow.state = $entry.Fields['state'] ?? [System.DBNull]::Value;
            $errorRow.user_defined = $entry.Fields['user_defined'] ?? [System.DBNull]::Value;
            $errorRow.callstack = $entry.Actions['callstack'] ?? [System.DBNull]::Value;
            $errorRow.database_id = $entry.Actions['database_id'] ?? [System.DBNull]::Value;
            $errorRow.session_id = $entry.Actions['session_id'] ?? [System.DBNull]::Value;
            $ErrorReportedTable.Rows.Add($errorRow);
            $ErrorReportedCount++;
        }
        elseif($entry.Name -eq "security_error_ring_buffer_recorded")
        {
            $securityErrorCode = [uint32]($entry.Fields['error_code'] ?? 0);
            if($securityErrorCode -ne [uint32]3221225534)
            {
                $securityRow = $SecurityErrorTable.NewRow();
                $securityRow.api_name = $entry.Fields['api_name'] ?? [System.DBNull]::Value;
                $securityRow.call_stack = $entry.Fields['call_stack'] ?? [System.DBNull]::Value;
                $securityRow.calling_api_name = $entry.Fields['calling_api_name'] ?? [System.DBNull]::Value;
                $securityRow.error_code = [int32]$securityErrorCode;
                $securityRow.id = $entry.Fields['id'] ?? [System.DBNull]::Value;
                $securityRow.session_id = $entry.Fields['session_id'] ?? [System.DBNull]::Value;
                $securityRow.timestamp = $entry.Fields['timestamp'] ?? [System.DBNull]::Value;
                $SecurityErrorTable.Rows.Add($securityRow);
                $SecurityErrorCount++;
            }
        }
        elseif($entry.Name -eq "xml_deadlock_report")
        {
            $deadlockXml = [xml]$entry.Fields['xml_report'];
            $victimIds = @($deadlockXml.deadlock.'victim-list'.victimProcess | ForEach-Object { $_.id });
            $processNodes = @($deadlockXml.deadlock.'process-list'.process);
            $resourceNodes = @($deadlockXml.deadlock.'resource-list'.ChildNodes | Where-Object {$_.NodeType -eq [System.Xml.XmlNodeType]::Element});

            $deadlockReportRow = $XmlDeadlockReportTable.NewRow();
            $deadlockReportRow.timestamp = $entryTimestampUTC;
            $deadlockReportRow.victim_process_ids = $victimIds -join ',';
            $deadlockReportRow.process_count = $processNodes.Count;
            $deadlockReportRow.resource_count = $resourceNodes.Count;
            $deadlockReportRow.xml_report = $entry.Fields['xml_report'] ?? [System.DBNull]::Value;
            $XmlDeadlockReportTable.Rows.Add($deadlockReportRow);

            foreach($processNode in $processNodes)
            {
                $processId = Get-XmlAttributeValue -Element $processNode -Name 'id';
                $executionStackFrames = @($processNode.executionStack.frame | ForEach-Object {
                    $frameText = Get-XmlAttributeValue -Element $_ -Name 'procname';
                    $frameText += ' line=' + (Get-XmlAttributeValue -Element $_ -Name 'line');
                    $frameText += ' sql=' + $_.InnerText;
                    $frameText
                });

                $processRow = $XmlDeadlockProcessTable.NewRow();
                $processRow.timestamp = $entryTimestampUTC;
                $processRow.is_victim = $victimIds -contains $processId;
                $processRow.process_id = $processId ?? [System.DBNull]::Value;
                $processRow.taskpriority = (Get-XmlAttributeValue -Element $processNode -Name 'taskpriority') ?? [System.DBNull]::Value;
                $processRow.logused = (Get-XmlAttributeValue -Element $processNode -Name 'logused') ?? [System.DBNull]::Value;
                $processRow.waitresource = (Get-XmlAttributeValue -Element $processNode -Name 'waitresource') ?? [System.DBNull]::Value;
                $processRow.waittime = (Get-XmlAttributeValue -Element $processNode -Name 'waittime') ?? [System.DBNull]::Value;
                $processRow.ownerId = (Get-XmlAttributeValue -Element $processNode -Name 'ownerId') ?? [System.DBNull]::Value;
                $processRow.transactionname = (Get-XmlAttributeValue -Element $processNode -Name 'transactionname') ?? [System.DBNull]::Value;
                $processRow.lasttranstarted = (Get-XmlAttributeValue -Element $processNode -Name 'lasttranstarted') ?? [System.DBNull]::Value;
                $processRow.XDES = (Get-XmlAttributeValue -Element $processNode -Name 'XDES') ?? [System.DBNull]::Value;
                $processRow.lockMode = (Get-XmlAttributeValue -Element $processNode -Name 'lockMode') ?? [System.DBNull]::Value;
                $processRow.schedulerid = (Get-XmlAttributeValue -Element $processNode -Name 'schedulerid') ?? [System.DBNull]::Value;
                $processRow.kpid = (Get-XmlAttributeValue -Element $processNode -Name 'kpid') ?? [System.DBNull]::Value;
                $processRow.status = (Get-XmlAttributeValue -Element $processNode -Name 'status') ?? [System.DBNull]::Value;
                $processRow.spid = (Get-XmlAttributeValue -Element $processNode -Name 'spid') ?? [System.DBNull]::Value;
                $processRow.sbid = (Get-XmlAttributeValue -Element $processNode -Name 'sbid') ?? [System.DBNull]::Value;
                $processRow.ecid = (Get-XmlAttributeValue -Element $processNode -Name 'ecid') ?? [System.DBNull]::Value;
                $processRow.priority = (Get-XmlAttributeValue -Element $processNode -Name 'priority') ?? [System.DBNull]::Value;
                $processRow.trancount = (Get-XmlAttributeValue -Element $processNode -Name 'trancount') ?? [System.DBNull]::Value;
                $processRow.lastbatchstarted = (Get-XmlAttributeValue -Element $processNode -Name 'lastbatchstarted') ?? [System.DBNull]::Value;
                $processRow.lastbatchcompleted = (Get-XmlAttributeValue -Element $processNode -Name 'lastbatchcompleted') ?? [System.DBNull]::Value;
                $processRow.lastattention = (Get-XmlAttributeValue -Element $processNode -Name 'lastattention') ?? [System.DBNull]::Value;
                $processRow.clientapp = (Get-XmlAttributeValue -Element $processNode -Name 'clientapp') ?? [System.DBNull]::Value;
                $processRow.hostname = (Get-XmlAttributeValue -Element $processNode -Name 'hostname') ?? [System.DBNull]::Value;
                $processRow.hostpid = (Get-XmlAttributeValue -Element $processNode -Name 'hostpid') ?? [System.DBNull]::Value;
                $processRow.loginname = (Get-XmlAttributeValue -Element $processNode -Name 'loginname') ?? [System.DBNull]::Value;
                $processRow.isolationlevel = (Get-XmlAttributeValue -Element $processNode -Name 'isolationlevel') ?? [System.DBNull]::Value;
                $processRow.xactid = (Get-XmlAttributeValue -Element $processNode -Name 'xactid') ?? [System.DBNull]::Value;
                $processRow.currentdb = (Get-XmlAttributeValue -Element $processNode -Name 'currentdb') ?? [System.DBNull]::Value;
                $processRow.currentdbname = (Get-XmlAttributeValue -Element $processNode -Name 'currentdbname') ?? [System.DBNull]::Value;
                $processRow.lockTimeout = (Get-XmlAttributeValue -Element $processNode -Name 'lockTimeout') ?? [System.DBNull]::Value;
                $processRow.clientoption1 = (Get-XmlAttributeValue -Element $processNode -Name 'clientoption1') ?? [System.DBNull]::Value;
                $processRow.clientoption2 = (Get-XmlAttributeValue -Element $processNode -Name 'clientoption2') ?? [System.DBNull]::Value;
                $processRow.execution_stack = if($executionStackFrames.Count -eq 0) {[System.DBNull]::Value} else {$executionStackFrames -join "`n"};
                $processRow.inputbuf = if($null -eq $processNode.inputbuf) {[System.DBNull]::Value} elseif([string]::IsNullOrEmpty([string]$processNode.inputbuf.InnerText)) {[System.DBNull]::Value} else {[string]$processNode.inputbuf.InnerText};
                $XmlDeadlockProcessTable.Rows.Add($processRow);
            }

            foreach($resourceNode in $resourceNodes)
            {
                $ownerIds = @($resourceNode.'owner-list'.owner | ForEach-Object { Get-XmlAttributeValue -Element $_ -Name 'id' });
                $waiterIds = @($resourceNode.'waiter-list'.waiter | ForEach-Object { Get-XmlAttributeValue -Element $_ -Name 'id' });

                $resourceRow = $XmlDeadlockResourceTable.NewRow();
                $resourceRow.timestamp = $entryTimestampUTC;
                $resourceRow.resource_type = $resourceNode.Name;
                $resourceRow.resource_id = (Get-XmlAttributeValue -Element $resourceNode -Name 'id') ?? [System.DBNull]::Value;
                $resourceRow.hobtid = (Get-XmlAttributeValue -Element $resourceNode -Name 'hobtid') ?? [System.DBNull]::Value;
                $resourceRow.dbid = (Get-XmlAttributeValue -Element $resourceNode -Name 'dbid') ?? [System.DBNull]::Value;
                $resourceRow.objectname = (Get-XmlAttributeValue -Element $resourceNode -Name 'objectname') ?? [System.DBNull]::Value;
                $resourceRow.indexname = (Get-XmlAttributeValue -Element $resourceNode -Name 'indexname') ?? [System.DBNull]::Value;
                $resourceRow.id = (Get-XmlAttributeValue -Element $resourceNode -Name 'id') ?? [System.DBNull]::Value;
                $resourceRow.mode = (Get-XmlAttributeValue -Element $resourceNode -Name 'mode') ?? [System.DBNull]::Value;
                $resourceRow.associatedObjectId = (Get-XmlAttributeValue -Element $resourceNode -Name 'associatedObjectId') ?? [System.DBNull]::Value;
                $resourceRow.owner_process_ids = $ownerIds -join ',';
                $resourceRow.waiter_process_ids = $waiterIds -join ',';
                $resourceRow.resource_xml = $resourceNode.OuterXml;
                $XmlDeadlockResourceTable.Rows.Add($resourceRow);
            }

            $XmlDeadlockCount++;
        }
        elseif($entry.Name -eq "wait_info" -or $entry.Name -eq "wait_info_external")
        {
            $waitRow = $WaitTable.NewRow();
            $waitRow.timestamp = $entryTimestampUTC;
            $waitRow.wait_type = $entry.Fields["wait_type"] ?? [System.DBNull]::Value;
            $waitRow.duration = $entry.Fields["duration"] ?? [System.DBNull]::Value;
            $waitRow.signal_duration = $entry.Fields["signal_duration"] ?? [System.DBNull]::Value;
            $waitRow.wait_resource = $entry.Fields["wait_resource"] ?? [System.DBNull]::Value;
            $waitRow.session_id = $entry.Actions["session_id"] ?? [System.DBNull]::Value;
            $waitRow.opcode = $entry.Fields["opcode"] ?? [System.DBNull]::Value;
            $waitRow.callstack_rva = $entry.Actions["callstack_rva"] ?? $entry.Actions["callstack"] ?? [System.DBNull]::Value;
            $WaitTable.Rows.Add($waitRow);

            $WaitCount++;
        }
        #elseif($entry.Name -ne "wait_info"){continue}
        else 
        {
            $xml = [xml]$entry.Fields["data"];
            

            switch($entry.Fields["component"].ToUpper())
            {
                'IO_SUBSYSTEM'
                {
                    $IOCount++;          

                    $statRow = $IOStatsTable.NewRow();
                    $statRow.timestamp = $entryTimestampUTC;
                    $statRow.ioLatchTimeouts = $xml.ioSubsystem.ioLatchTimeouts ?? [System.DBNull]::Value;
                    $statRow.intervalLongIos = $xml.ioSubsystem.intervalLongIos ?? [System.DBNull]::Value;
                    $statRow.totalLongIos = $xml.ioSubsystem.totalLongIos ?? [System.DBNull]::Value;
                    $IOStatsTable.Rows.Add($statRow);

                    foreach($pendingReq in $xml.ioSubsystem.longestPendingRequests.pendingRequest)
                    {
                        $reqRow = $IOPendingReqsTable.NewRow();
                        $reqRow.timestamp = $entryTimestampUTC;
                        $reqRow.duration = $pendingReq.duration ?? [System.DBNull]::Value;
                        $reqRow.filePath = $pendingReq.filePath ?? [System.DBNull]::Value;
                        $reqRow.offset = $pendingReq.offset ?? [System.DBNull]::Value;
                        $reqRow.handle = $pendingReq.handle ?? [System.DBNull]::Value;
                        $IOPendingReqsTable.Rows.Add($reqRow);
                    }

                }
                'QUERY_PROCESSING'
                {
                    $QPCount++;
                
                    # Summary Stats
                    $statRow = $QPStatsTable.NewRow();
                    $statRow.timestamp = $entryTimestampUTC;
                    $statRow.maxWorkers = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'maxWorkers') ?? [System.DBNull]::Value;
                    $statRow.workersIdle = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'workersIdle') ?? [System.DBNull]::Value;
                    $statRow.workersCreated = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'workersCreated') ?? [System.DBNull]::Value;
                    $statRow.tasksCompletedWithinInterval = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'tasksCompletedWithinInterval') ?? [System.DBNull]::Value;
                    $statRow.pendingTasks = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'pendingTasks') ?? [System.DBNull]::Value;
                    $statRow.oldestPendingTaskWaitingTime = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'oldestPendingTaskWaitingTime') ?? [System.DBNull]::Value;
                    $statRow.hasUnresolvableDeadlockOccurred = if($null -eq $xml.hasUnresolvableDeadlockOccurred) {[System.DBNull]::Value} else {(ConvertTo-Bool $xml.hasUnresolvableDeadlockOccurred.ToString().Replace('>','').Replace('<',''))} ;
                    $statRow.hasDeadlockedSchedulersOccurred = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'hasDeadlockedSchedulersOccurred') ?? [System.DBNull]::Value;
                    $statRow.trackingNonYieldingScheduler = (Get-XmlAttributeValue -Element $xml.queryProcessing -Name 'trackingNonYieldingScheduler') ?? [System.DBNull]::Value;
                    $QPStatsTable.Rows.Add($statRow);

                    # Waits
                    foreach($waitInfo in $xml.queryProcessing.topWaits.nonPreemptive.byCount.wait)
                    {
                        if($null -ne $waitInfo.waitType -and ($QPWaitsTable.Select("timestamp = '$entryTimestampUTC' AND waitType = '$($waitInfo.waitType)'").Count -eq 0))
                        {
                            $waitRow = $QPWaitsTable.NewRow();
                            $waitRow.timestamp = $entryTimestampUTC;
                            $waitRow.isPreemptive = $false;
                            $waitRow.waitType = $waitInfo.waitType ?? [System.DBNull]::Value;
                            $waitRow.waits = $waitInfo.waits ?? [System.DBNull]::Value;
                            $waitRow.averageWaitTime = $waitInfo.averageWaitTime ?? [System.DBNull]::Value;
                            $waitRow.maxWaitTime = $waitInfo.maxWaitTime ?? [System.DBNull]::Value;
                            $QPWaitsTable.Rows.Add($waitRow);
                        }
                    }
                    foreach($waitInfo in $xml.queryProcessing.topWaits.nonPreemptive.byCount.wait)
                    {
                        if(($null -ne $waitInfo.waitType) -and ($QPWaitsTable.Select("timestamp = '$entryTimestampUTC' AND waitType = '$($waitInfo.waitType)'").Count -eq 0))
                        {
                            $waitRow = $QPWaitsTable.NewRow();
                            $waitRow.timestamp = $entryTimestampUTC;
                            $waitRow.isPreemptive = $false;
                            $waitRow.waitType = $waitInfo.waitType ?? [System.DBNull]::Value;
                            $waitRow.waits = $waitInfo.waits ?? [System.DBNull]::Value;
                            $waitRow.averageWaitTime = $waitInfo.averageWaitTime ?? [System.DBNull]::Value;
                            $waitRow.maxWaitTime = $waitInfo.maxWaitTime ?? [System.DBNull]::Value;
                            $QPWaitsTable.Rows.Add($waitRow);
                        }
                    }
                    foreach($waitInfo in $xml.queryProcessing.topWaits.preemptive.byCount.wait)
                    {
                        if($null -ne $waitInfo.waitType)
                        {
                            $waitRow = $QPWaitsTable.NewRow();
                            $waitRow.timestamp = $entryTimestampUTC;
                            $waitRow.isPreemptive = $true;
                            $waitRow.waitType = $waitInfo.waitType ?? [System.DBNull]::Value;
                            $waitRow.waits = $waitInfo.waits ?? [System.DBNull]::Value;
                            $waitRow.averageWaitTime = $waitInfo.averageWaitTime ?? [System.DBNull]::Value;
                            $waitRow.maxWaitTime = $waitInfo.maxWaitTime ?? [System.DBNull]::Value;
                            $QPWaitsTable.Rows.Add($waitRow);
                        }
                    }
                    foreach($waitInfo in $xml.queryProcessing.topWaits.preemptive.byCount.wait)
                    {
                        if(($null -ne $waitInfo.waitType) -and ($QPWaitsTable.Select("timestamp = '$entryTimestampUTC' AND waitType = '$($waitInfo.waitType)'").Count -eq 0))
                        {
                            $waitRow = $QPWaitsTable.NewRow();
                            $waitRow.timestamp = $entryTimestampUTC;
                            $waitRow.isPreemptive = $true;
                            $waitRow.waitType = $waitInfo.waitType ?? [System.DBNull]::Value;
                            $waitRow.waits = $waitInfo.waits ?? [System.DBNull]::Value;
                            $waitRow.averageWaitTime = $waitInfo.averageWaitTime ?? [System.DBNull]::Value;
                            $waitRow.maxWaitTime = $waitInfo.maxWaitTime ?? [System.DBNull]::Value;
                            $QPWaitsTable.Rows.Add($waitRow);
                        }
                    }

                    # CPU-intensive Requests
                    foreach($cpuRequest in $xml.queryProcessing.cpuIntensiveRequests.request)
                    {
                        $cpuRow = $QPCpuIntReqsTable.NewRow();
                        $cpuRow.timestamp = $entryTimestampUTC;
                        $cpuRow.sessionId = $cpuRequest.sessionId ?? [System.DBNull]::Value;
                        $cpuRow.requestId = $cpuRequest.requestId ?? [System.DBNull]::Value;
                        $cpuRow.command = $cpuRequest.command ?? [System.DBNull]::Value;
                        $cpuRow.taskAddress = $cpuRequest.taskAddress ?? [System.DBNull]::Value;
                        $cpuRow.cpuUtilization = $cpuRequest.cpuUtilization ?? [System.DBNull]::Value;
                        $cpuRow.cpuTimeMs = $cpuRequest.cpuTimeMs ?? [System.DBNull]::Value;
                        $QPCpuIntReqsTable.Rows.Add($cpuRow);
                    }

                    # Blocking Chain
                    foreach($blockReport in $xml.queryProcessing.blockingTasks."blocked-process-report")
                    {
                            $blockRow = $QPBlockingTable.NewRow();
                            $blockRow.timestamp = $entryTimestampUTC;

                            $blockedProc = $blockReport."blocked-process".process;
                            $blockingProc = $blockReport."blocking-process".process;

                            # Extract details from blocked process
                            $blockRow.blockedid = $blockedProc.id ?? [System.DBNull]::Value;
                            $blockRow.blockedstatus = $blockedProc.status ?? [System.DBNull]::Value;
                            $blockRow.blockedtaskpriority = $blockedProc.taskpriority ?? [System.DBNull]::Value;
                            $blockRow.blockedlogused = $blockedProc.logused ?? [System.DBNull]::Value;
                            $blockRow.blockedwaitresource = $blockedProc.waitresource ?? [System.DBNull]::Value;
                            $blockRow.blockedwaittime = $blockedProc.waittime ?? [System.DBNull]::Value;
                            $blockRow.blockedownerId = $blockedProc.ownerId ?? [System.DBNull]::Value;
                            $blockRow.blockedtransactionname = $blockedProc.transactionname ?? [System.DBNull]::Value;
                            $blockRow.blockedlasttranstarted = $blockedProc.lasttranstarted ?? [System.DBNull]::Value;
                            $blockRow.blockedXDES = $blockedProc.XDES ?? [System.DBNull]::Value;
                            $blockRow.blockedlockMode = $blockedProc.lockMode ?? [System.DBNull]::Value;
                            $blockRow.blockedschedulerid = $blockedProc.schedulerid ?? [System.DBNull]::Value;
                            $blockRow.blockedkpid = $blockedProc.kpid ?? [System.DBNull]::Value;
                            $blockRow.blockedspid = $blockedProc.spid ?? [System.DBNull]::Value;
                            $blockRow.blockedsbid = $blockedProc.sbid ?? [System.DBNull]::Value;
                            $blockRow.blockedecid = $blockedProc.ecid ?? [System.DBNull]::Value;
                            $blockRow.blockedclientapp = $blockedProc.clientapp ?? [System.DBNull]::Value;
                            $blockRow.blockedhostname = $blockedProc.hostname ?? [System.DBNull]::Value;
                            $blockRow.blockedhostpid = $blockedProc.hostpid ?? [System.DBNull]::Value;
                            $blockRow.blockedloginname = $blockedProc.loginname ?? [System.DBNull]::Value;
                            $blockRow.blockedisolationlevel = $blockedProc.isolationlevel ?? [System.DBNull]::Value;
                            $blockRow.blockedxactid = $blockedProc.xactid ?? [System.DBNull]::Value;
                            $blockRow.blockedcurrentdb = $blockedProc.currentdb ?? [System.DBNull]::Value;
                            $blockRow.blockedcurrentdbname = $blockedProc.currentdbname ?? [System.DBNull]::Value;
                            $blockRow.blockedinputbuf = $blockedProc.inputbuf ?? [System.DBNull]::Value;
                            $blockRow.blockedexecutionStack = $blockedProc.executionStack ?? [System.DBNull]::Value;

                            # Extract details from blocking process
                            $blockRow.blockerid = $blockingProc.id ?? [System.DBNull]::Value;
                            $blockRow.blockerstatus = $blockingProc.status ?? [System.DBNull]::Value;
                            $blockRow.blockertaskpriority = $blockingProc.taskpriority ?? [System.DBNull]::Value;
                            $blockRow.blockerlogused = $blockingProc.logused ?? [System.DBNull]::Value;
                            $blockRow.blockerwaitresource = $blockingProc.waitresource ?? [System.DBNull]::Value;
                            $blockRow.blockerwaittime = $blockingProc.waittime ?? [System.DBNull]::Value;
                            $blockRow.blockerownerId = $blockingProc.ownerId ?? [System.DBNull]::Value;
                            $blockRow.blockertransactionname = $blockingProc.transactionname ?? [System.DBNull]::Value;
                            $blockRow.blockerlasttranstarted = $blockingProc.lasttranstarted ?? [System.DBNull]::Value;
                            $blockRow.blockerXDES = $blockingProc.XDES ?? [System.DBNull]::Value;
                            $blockRow.blockerlockMode = $blockingProc.lockMode ?? [System.DBNull]::Value;
                            $blockRow.blockerschedulerid = $blockingProc.schedulerid ?? [System.DBNull]::Value;
                            $blockRow.blockerkpid = $blockingProc.kpid ?? [System.DBNull]::Value;
                            $blockRow.blockerspid = $blockingProc.spid ?? [System.DBNull]::Value;
                            $blockRow.blockersbid = $blockingProc.sbid ?? [System.DBNull]::Value;
                            $blockRow.blockerecid = $blockingProc.ecid ?? [System.DBNull]::Value;
                            $blockRow.blockerclientapp = $blockingProc.clientapp ?? [System.DBNull]::Value;
                            $blockRow.blockerhostname = $blockingProc.hostname ?? [System.DBNull]::Value;
                            $blockRow.blockerhostpid = $blockingProc.hostpid ?? [System.DBNull]::Value;
                            $blockRow.blockerloginname = $blockingProc.loginname ?? [System.DBNull]::Value;
                            $blockRow.blockerisolationlevel = $blockingProc.isolationlevel ?? [System.DBNull]::Value;
                            $blockRow.blockerxactid = $blockingProc.xactid ?? [System.DBNull]::Value;
                            $blockRow.blockercurrentdb = $blockingProc.currentdb ?? [System.DBNull]::Value;
                            $blockRow.blockercurrentdbname = $blockingProc.currentdbname ?? [System.DBNull]::Value;
                            $blockRow.blockerinputbuf = $blockingProc.inputbuf ?? [System.DBNull]::Value;
                            $blockRow.blockerexecutionStack = $blockingProc.executionStack ?? [System.DBNull]::Value;

                            $QPBlockingTable.Rows.Add($blockRow);
                    }
                }
                'RESOURCE'
                {
                    $ResCount++;
                
                    $statRow = $ResStatsTable.NewRow();
                    $statRow.timestamp = $entryTimestampUTC;
                    $statRow.lastNotification = (Get-XmlAttributeValue -Element $xml.resource -Name 'lastNotification') ?? [System.DBNull]::Value;
                    $statRow.outOfMemoryExceptions = (Get-XmlAttributeValue -Element $xml.resource -Name 'outOfMemoryExceptions') ?? [System.DBNull]::Value;
                    $isAnyPoolOutOfMemory = (Get-XmlAttributeValue -Element $xml.resource -Name 'isAnyPoolOutOfMemory');
                    $statRow.isAnyPoolOutOfMemory = if([string]::IsNullOrEmpty($isAnyPoolOutOfMemory)) {[System.DBNull]::Value} else {(ConvertTo-Bool $isAnyPoolOutOfMemory)};
                    $statRow.processOutOfMemoryPeriod = (Get-XmlAttributeValue -Element $xml.resource -Name 'processOutOfMemoryPeriod') ?? [System.DBNull]::Value;
                    $ResStatsTable.Rows.Add($statRow);

                    $memRow = $ResMemReportTable.NewRow();
                    $memRow.timestamp = $entryTimestampUTC;

                    foreach($entry in $xml.resource.memoryReport.entry)
                    {
                        $attr = Get-XmlAttributeValue -Element $entry -Name 'description';
                        $val = (Get-XmlAttributeValue -Element $entry -Name 'value') ?? [System.DBNull]::Value;
                        switch($attr)
                        {
                            "Available Physical Memory"
                            {
                                $memRow.AvailablePhysicalMemory = $val;
                                break;
                            }
                            "Available Virtual Memory"
                            {
                                $memRow.AvailableVirtualMemory = $val;
                                break;
                            }
                            "Available Paging File"
                            {
                                $memRow.AvailablePagingFile = $val;
                                break;
                            }
                            "Working Set"
                            {
                                $memRow.WorkingSet = $val;
                                break;
                            }
                            "Percent of Committed Memory in WS"
                            {
                                $memRow.PercentofCommittedMemoryinWS = $val;
                                break;  
                            }
                            "Page Faults"
                            {
                                $memRow.PageFaults = $val;
                                break;
                            }
                            "System physical memory high"
                            {
                                $memRow.Systemphysicalmemoryhigh = if([System.DBNull]::Value -eq $val) {$val} else {(ConvertTo-Bool $val)} ;
                                break;
                            }
                            "System physical memory low"
                            {
                                $memRow.Systemphysicalmemorylow = if([System.DBNull]::Value -eq $val) {$val} else {(ConvertTo-Bool $val)} ;
                                break;
                            }
                            "Process physical memory low"
                            {
                                $memRow.Processphysicalmemorylow = if([System.DBNull]::Value -eq $val) {$val} else {(ConvertTo-Bool $val)} ;
                                break;
                            }
                            "Process virtual memory low"
                            {
                                $memRow.Processvirtualmemorylow = if([System.DBNull]::Value -eq $val) {$val} else {(ConvertTo-Bool $val)} ;
                                break;
                            }
                            "VM Reserved"
                            {
                                $memRow.VMReserved = $val;
                                break;
                            }
                            "VM Committed"
                            {
                                $memRow.VMCommitted = $val;
                                break;
                            }
                            "Locked Pages Allocated" 
                            {
                                $memRow.LockedPagesAllocated = $val;
                                break;
                            }
                            "Large Pages Allocated" 
                            {
                                $memRow.LargePagesAllocated = $val;
                                break;
                                
                            } 
                            "Emergency Memory"      
                            {
                                $memRow.EmergencyMemory = $val;
                                break;
                                
                            } 
                            "Emergency Memory In Use"
                            {
                                $memRow.EmergencyMemoryinUse = $val;
                                break;
                                }
                            "Target Committed"       
                            {
                                $memRow.TargetCommitted = $val;
                                break;
                                }
                            "Current Committed"      
                            {
                                $memRow.CurrentCommitted = $val;
                                break;
                                }
                            "Pages Allocated"        
                            {
                                $memRow.PagesAllocated = $val;
                                break;
                                }
                            "Pages Reserved"         
                            {
                                $memRow.PagesReserved = $val;
                                break;
                            }
                            "Pages Free"             
                            {
                                $memRow.PagesFree = $val;
                                break;
                                }
                            "Pages In Use"           
                            {
                                $memRow.PagesInUse = $val;
                                break;
                                }
                            "Page Alloc Potential"   
                            {
                                $memRow.PageAllocPotential = $val;
                                break;
                                }
                            "NUMA Growth Phase"      
                            {
                                $memRow.NUMAGrowthPhase = $val;
                                break;
                                }
                            "Last OOM Factor"        
                            {
                                $memRow.LastOOMFactor = $val;
                                break;
                                }
                            "Last OS Error"          
                            {
                                $memRow.LastOSError = $val;
                                break;
                            }
                            default {}

                        }
                    }

                    
                    $ResMemReportTable.Rows.Add($memRow);
                }
                '6ERZP7ZDQ522AG'
                {
                    $availabilityRow = $AvailabilityGroupTable.NewRow();
                    $availabilityRow.timestamp = $entryTimestampUTC;
                    $availabilityRow.component = $entry.Fields['component'] ?? [System.DBNull]::Value;
                    $availabilityRow.component_type = $entry.Fields['component_type'] ?? [System.DBNull]::Value;
                    $availabilityRow.creation_time = $entry.Fields['creation_time'] ?? [System.DBNull]::Value;
                    $availabilityRow.state = $entry.Fields['state'] ?? [System.DBNull]::Value;
                    $availabilityRow.state_desc = $entry.Fields['state_desc'] ?? [System.DBNull]::Value;
                    $availabilityRow.instance_name = $entry.Fields['instance_name'] ?? [System.DBNull]::Value;
                    $availabilityRow.node_name = $entry.Fields['node_name'] ?? [System.DBNull]::Value;
                    $availabilityRow.resourceID = (Get-XmlAttributeValue -Element $xml.availabilityGroup -Name 'resourceID') ?? [System.DBNull]::Value;
                    $leaseValid = Get-XmlAttributeValue -Element $xml.availabilityGroup -Name 'leaseValid';
                    $availabilityRow.leaseValid = if([string]::IsNullOrEmpty($leaseValid)) {[System.DBNull]::Value} else {(ConvertTo-Bool $leaseValid)};
                    $AvailabilityGroupTable.Rows.Add($availabilityRow);
                    $AvailabilityGroupCount++;
                }
                'EVENTS'
                {
                    foreach($session in @($xml.events.session))
                    {
                        foreach($ring in @($session.RingBufferTarget))
                        {
                            foreach($nestedEvent in @($ring.event))
                            {
                                switch([string]$nestedEvent.name)
                                {
                                    'connectivity_ring_buffer_recorded'
                                    {
                                        $nestedRow = $ConnectivityTable.NewRow();
                                        $nestedFields = @('call_stack','exec_classifier_ms','find_login_ms','id','is_client','local_host','local_port','login_task_enqueued_ms','login_trigger_and_resource_governor_processing_ms','logon_triggers_ms','network_reads_ms','network_writes_ms','os_error','remote_host','remote_port','session_id','session_recover_ms','sni_consumer_error','sni_error','sni_provider','source','ssl_enqueue_ms','ssl_net_reads_ms','ssl_net_writes_ms','ssl_processing_ms','ssl_secure_calls_ms','sspi_enqueue_ms','sspi_net_reads_ms','sspi_net_writes_ms','sspi_processing_ms','sspi_secure_calls_ms','state','tds_flags','tds_input_buffer_bytes','tds_input_buffer_error','tds_output_buffer_error','timestamp','total_login_time_ms','type');
                                        foreach($field in $nestedFields)
                                        {
                                            $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                            $nestedRow[$field] = if($null -eq $value) {[System.DBNull]::Value} elseif($field -eq 'is_client') {(ConvertTo-Bool $value)} else {$value};
                                        }
                                        $nestedGuid = Get-NestedXeFieldValue -EventElement $nestedEvent -Name 'connection_id';
                                        $nestedPeerGuid = Get-NestedXeFieldValue -EventElement $nestedEvent -Name 'connection_peer_id';
                                        $nestedRow.connection_id = if([string]::IsNullOrEmpty($nestedGuid)) {[System.DBNull]::Value} else {$nestedGuid};
                                        $nestedRow.connection_peer_id = if([string]::IsNullOrEmpty($nestedPeerGuid)) {[System.DBNull]::Value} else {$nestedPeerGuid};
                                        $ConnectivityTable.Rows.Add($nestedRow);
                                        $ConnectivityCount++;
                                    }
                                    'error_reported'
                                    {
                                        $nestedErrorRow = $ErrorReportedTable.NewRow();
                                        $nestedErrorRow.timestamp = $entryTimestampUTC;
                                        $nestedErrorFields = @('category','destination','error_number','is_intercepted','message','severity','state','user_defined');
                                        foreach($field in $nestedErrorFields)
                                        {
                                            $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                            $nestedErrorRow[$field] = if($null -eq $value) {[System.DBNull]::Value} elseif($field -eq 'is_intercepted' -or $field -eq 'user_defined') {(ConvertTo-Bool $value)} else {$value};
                                        }
                                        $nestedErrorRow.callstack = [System.DBNull]::Value;
                                        $nestedErrorRow.database_id = [System.DBNull]::Value;
                                        $nestedErrorRow.session_id = [System.DBNull]::Value;
                                        $ErrorReportedTable.Rows.Add($nestedErrorRow);
                                        $ErrorReportedCount++;
                                    }
                                    'scheduler_monitor_system_health_ring_buffer_recorded'
                                    {
                                        $nestedSchedulerRow = $SchedulerMonitorTable.NewRow();
                                        foreach($field in @('call_stack','id','kernel_mode_time','memory_utilization','page_faults','process_utilization','system_idle','timestamp','user_mode_time','working_set_delta'))
                                        {
                                            $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                            $nestedSchedulerRow[$field] = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                        }
                                        $SchedulerMonitorTable.Rows.Add($nestedSchedulerRow);
                                        $SchedulerMonitorCount++;
                                    }
                                    'security_error_ring_buffer_recorded'
                                    {
                                        $nestedCode = Get-NestedXeFieldValue -EventElement $nestedEvent -Name 'error_code';
                                        if(-not [string]::IsNullOrEmpty($nestedCode) -and [uint32]$nestedCode -ne [uint32]3221225534)
                                        {
                                            $nestedSecurityRow = $SecurityErrorTable.NewRow();
                                            foreach($field in @('api_name','call_stack','calling_api_name','error_code','id','session_id','timestamp'))
                                            {
                                                $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                                $nestedSecurityRow[$field] = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                            }
                                            $SecurityErrorTable.Rows.Add($nestedSecurityRow);
                                            $SecurityErrorCount++;
                                        }
                                    }
                                    'memory_broker_ring_buffer_recorded'
                                    {
                                        $memoryBrokerRow = $MemoryBrokerTable.NewRow();
                                        $memoryBrokerRow.timestamp = $entryTimestampUTC;
                                        foreach($field in @('broker','call_stack','currently_allocated','currently_predicated','delta_time','id','memory_ratio','new_target','notification','overall','pool_metadata_id','previously_allocated','rate','timestamp'))
                                        {
                                            $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                            if($field -eq 'timestamp')
                                            {
                                                $memoryBrokerRow.ring_timestamp = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                            }
                                            else
                                            {
                                                $memoryBrokerRow[$field] = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                            }
                                        }
                                        $MemoryBrokerTable.Rows.Add($memoryBrokerRow);
                                        $MemoryBrokerCount++;
                                    }
                                    'resource_monitor_ring_buffer_recorded'
                                    {
                                        $resourceMonitorRow = $ResourceMonitorTable.NewRow();
                                        $resourceMonitorRow.timestamp = $entryTimestampUTC;
                                        foreach($field in @('apply_high_pm','apply_low_pm','available_extended_virtual_address_space_kb','available_page_file_kb','available_physical_memory_kb','available_virtual_address_space_kb','awe_kb','call_stack','committed_kb','id','is_process_in_job','is_process_physical_memory_low','is_process_virtual_memory_low','is_system_physical_memory_high','is_system_physical_memory_low','job_object_limit_job_mem_kb','job_object_limit_process_mem_kb','memory_node_id','memory_utilization_pct','node_id','notification','pages_kb','peak_job_memory_used_kb','peak_process_memory_used_kb','pool_indicators','process_indicators','reserved_kb','revert_high_pm','shared_committed_kb','system_indicators','target_kb','timestamp','total_page_file_kb','total_physical_memory_kb','total_virtual_address_space_kb'))
                                        {
                                            $value = Get-NestedXeFieldValue -EventElement $nestedEvent -Name $field;
                                            if($field -eq 'timestamp')
                                            {
                                                $resourceMonitorRow.ring_timestamp = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                            }
                                            elseif($field -like 'is_*')
                                            {
                                                $resourceMonitorRow[$field] = if($null -eq $value) {[System.DBNull]::Value} else {(ConvertTo-Bool $value)};
                                            }
                                            else
                                            {
                                                $resourceMonitorRow[$field] = if($null -eq $value) {[System.DBNull]::Value} else {$value};
                                            }
                                        }
                                        $ResourceMonitorTable.Rows.Add($resourceMonitorRow);
                                        $ResourceMonitorCount++;
                                    }
                                }
                            }
                        }
                    }
                }
                'SYSTEM'
                {
                    $SysCount++;
                
                    $sysRow = $SysTable.NewRow();
                    $sysRow.Timestamp = $entryTimestampUTC;
                    $sysRow.spinlockBackoffs = (Get-XmlAttributeValue -Element $xml.system -Name 'spinlockBackoffs') ?? [System.DBNull]::Value;
                    $sysRow.sickSpinlockType = (Get-XmlAttributeValue -Element $xml.system -Name 'sickSpinlockType') ?? [System.DBNull]::Value;
                    $sysRow.sickSpinlockTypeAfterAv = (Get-XmlAttributeValue -Element $xml.system -Name 'sickSpinlockTypeAfterAv') ?? [System.DBNull]::Value;
                    $sysRow.latchWarnings = (Get-XmlAttributeValue -Element $xml.system -Name 'latchWarnings') ?? [System.DBNull]::Value;
                    $isAccessViolationOccurred = (Get-XmlAttributeValue -Element $xml.system -Name 'isAccessViolationOccurred');
                    $sysRow.isAccessViolationOccurred = if([string]::IsNullOrEmpty($isAccessViolationOccurred)) {[System.DBNull]::Value} else {(ConvertTo-Bool $isAccessViolationOccurred)};
                    $sysRow.writeAccessViolationCount = (Get-XmlAttributeValue -Element $xml.system -Name 'writeAccessViolationCount') ?? [System.DBNull]::Value;
                    $sysRow.totalDumpRequests = (Get-XmlAttributeValue -Element $xml.system -Name 'totalDumpRequests') ?? [System.DBNull]::Value;
                    $sysRow.intervalDumpRequests = (Get-XmlAttributeValue -Element $xml.system -Name 'intervalDumpRequests') ?? [System.DBNull]::Value;
                    $sysRow.nonYieldingTasksReported = (Get-XmlAttributeValue -Element $xml.system -Name 'nonYieldingTasksReported') ?? [System.DBNull]::Value;
                    $sysRow.pageFaults = (Get-XmlAttributeValue -Element $xml.system -Name 'pageFaults') ?? [System.DBNull]::Value;
                    $sysRow.systemCpuUtilization = (Get-XmlAttributeValue -Element $xml.system -Name 'systemCpuUtilization') ?? [System.DBNull]::Value;
                    $sysRow.sqlCpuUtilization = (Get-XmlAttributeValue -Element $xml.system -Name 'sqlCpuUtilization') ?? [System.DBNull]::Value;
                    $sysRow.BadPagesDetected = (Get-XmlAttributeValue -Element $xml.system -Name 'BadPagesDetected') ?? [System.DBNull]::Value;
                    $sysRow.BadPagesFixed = (Get-XmlAttributeValue -Element $xml.system -Name 'BadPagesFixed') ?? [System.DBNull]::Value;
                    $sysRow.LastBadPageAddress = (Get-XmlAttributeValue -Element $xml.system -Name 'LastBadPageAddress') ?? [System.DBNull]::Value;
                    $SysTable.Rows.Add($sysRow);
                }
                default
                {
                    $OthCount++;
                }
            }
        }
    }

    #Load data into SQL Server after each file complete

    Write-Progress -Activity "Loading data into SQL Server" -CurrentOperation $xelfile
    foreach($table in $Tables)
    {
        Write-Progress -Activity "Loading data into SQL Server" -CurrentOperation $xelfile  -Status $table.TableName -PercentComplete 0

        if(!$sqlAuth)
        {
            $table | Write-SqlTableData -ServerInstance $SqlSrv -DatabaseName $Db -SchemaName $Schema -TableName $table.TableName -Force
        }
        else
        {
            $table | Write-SqlTableData -ServerInstance $SqlSrv -Credential $credential -DatabaseName $Db -SchemaName $Schema -TableName $table.TableName -Force
        }
        #$table | Write-SqlTableData -ServerInstance $SqlSrv -Credential -DatabaseName $Db -SchemaName $Schema -TableName $table.TableName -Force

        $table.Clear();
        Write-Progress -Activity "Loading data into SQL Server" -CurrentOperation $xelfile -Status $table.TableName -PercentComplete 100
    }
    Write-Progress -Activity "Loading data into SQL Server" -CurrentOperation $xelfile -PercentComplete 100 -Completed
}

"QPCount: $QPCount; ResCount: $ResCount; IOCount: $IOCount; SysCount: $SysCount; WaitCount: $WaitCount; SchedulerMonitorCount: $SchedulerMonitorCount; ConnectivityCount: $ConnectivityCount; ErrorReportedCount: $ErrorReportedCount; SecurityErrorCount: $SecurityErrorCount; XmlDeadlockCount: $XmlDeadlockCount; AvailabilityGroupCount: $AvailabilityGroupCount; MemoryBrokerCount: $MemoryBrokerCount; ResourceMonitorCount: $ResourceMonitorCount; WTFCount: $OthCount" | Out-Host

$QPStatsTable | Format-Table | Out-Host
