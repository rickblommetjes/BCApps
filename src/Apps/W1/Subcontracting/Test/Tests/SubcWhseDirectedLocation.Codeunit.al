// ------------------------------------------------------------------------------------------------
// Copyright (c) Microsoft Corporation. All rights reserved.
// Licensed under the MIT License. See License.txt in the project root for license information.
// ------------------------------------------------------------------------------------------------
namespace Microsoft.Manufacturing.Subcontracting.Test;

using Microsoft.Finance.GeneralLedger.Setup;
using Microsoft.Foundation.NoSeries;
using Microsoft.Inventory.Item;
using Microsoft.Inventory.Ledger;
using Microsoft.Inventory.Location;
using Microsoft.Inventory.Tracking;
using Microsoft.Manufacturing.Capacity;
using Microsoft.Manufacturing.Document;
using Microsoft.Manufacturing.MachineCenter;
using Microsoft.Manufacturing.Subcontracting;
using Microsoft.Manufacturing.WorkCenter;
using Microsoft.Purchases.Document;
using Microsoft.Purchases.Vendor;
using Microsoft.Warehouse.Activity;
using Microsoft.Warehouse.Document;
using Microsoft.Warehouse.History;
using Microsoft.Warehouse.Ledger;
using Microsoft.Warehouse.Setup;

codeunit 149929 "Subc. Whse Directed Location"
{
    // [FEATURE] Subcontracting Warehouse Receipt - Directed Put-away and Pick
    Subtype = Test;
    TestPermissions = Disabled;
    TestType = IntegrationTest;

    trigger OnRun()
    begin
        IsInitialized := false;
    end;

    var
        Assert: Codeunit Assert;
        LibraryERMCountryData: Codeunit "Library - ERM Country Data";
        LibraryManufacturing: Codeunit "Library - Manufacturing";
        LibraryRandom: Codeunit "Library - Random";
        LibrarySetupStorage: Codeunit "Library - Setup Storage";
        LibraryTestInitialize: Codeunit "Library - Test Initialize";
        LibraryWarehouse: Codeunit "Library - Warehouse";
        SubcLibraryMfgManagement: Codeunit "Subc. Library Mfg. Management";
        SubcontractingMgmtLibrary: Codeunit "Subc. Management Library";
        SubSetupLibrary: Codeunit "Subc. Setup Library";
        SubcWarehouseLibrary: Codeunit "Subc. Warehouse Library";
        IsInitialized: Boolean;

    local procedure Initialize()
    begin
        LibraryTestInitialize.OnTestInitialize(Codeunit::"Subc. Whse Directed Location");
        LibrarySetupStorage.Restore();

        if IsInitialized then
            exit;

        LibraryTestInitialize.OnBeforeTestSuiteInitialize(Codeunit::"Subc. Whse Directed Location");

        SubcontractingMgmtLibrary.Initialize();
        SubcLibraryMfgManagement.Initialize();
        SubSetupLibrary.InitSetupFields();

        LibraryERMCountryData.CreateVATData();
        LibraryERMCountryData.UpdateGeneralPostingSetup();
        SubSetupLibrary.InitialSetupForGenProdPostingGroup();
        SubcontractingMgmtLibrary.SetupInventorySetup();
        LibrarySetupStorage.Save(Database::"General Ledger Setup");

        IsInitialized := true;
        Commit();
        LibraryTestInitialize.OnAfterTestSuiteInitialize(Codeunit::"Subc. Whse Directed Location");
    end;

    [Test]
    procedure LastOperationReceiptAndPutAwayOnDirectedLocation()
    var
        Item: Record Item;
        Location: Record Location;
        PostedWhseReceiptHeader: Record "Posted Whse. Receipt Header";
        ProductionOrder: Record "Production Order";
        PurchaseHeader: Record "Purchase Header";
        PurchaseLine: Record "Purchase Line";
        WarehouseActivityHeader: Record "Warehouse Activity Header";
        WarehouseReceiptHeader: Record "Warehouse Receipt Header";
        WorkCenter: array[2] of Record "Work Center";
        Quantity: Decimal;
    begin
        // [SCENARIO] The last operation is received with a warehouse receipt and put away on a directed put-away and pick location
        Initialize();
        Quantity := LibraryRandom.RandIntInRange(5, 10);

        // [GIVEN] A released production order on a directed location and a subcontracting purchase order for the last operation
        CreateSubcontractingOrderOnDirectedLocation(Item, Location, ProductionOrder, PurchaseHeader, PurchaseLine, WorkCenter, 2, false, Quantity);

        // [WHEN] The warehouse receipt is created and posted
        SubcWarehouseLibrary.CreateWarehouseReceiptFromPurchaseOrder(PurchaseHeader, WarehouseReceiptHeader);
        VerifyWarehouseReceiptLineBin(WarehouseReceiptHeader, Location."Receipt Bin Code");
        SubcWarehouseLibrary.PostWarehouseReceipt(WarehouseReceiptHeader, PostedWhseReceiptHeader);

        // [THEN] The output and the capacity are posted and the subcontracted operation is finished
        SubcWarehouseLibrary.VerifyItemLedgerEntry(Item."No.", Quantity, Location.Code);
        SubcWarehouseLibrary.VerifyCapacityLedgerEntry(WorkCenter[2]."No.", Quantity);
        VerifyRoutingLineFinished(PurchaseLine, true);

        // [THEN] The output is recorded once in the warehouse, in the receipt bin
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", Quantity);
        VerifyWarehouseQuantity(Item."No.", Location.Code, '', Quantity);

        // [WHEN] The put-away is registered
        FindPutAway(PostedWhseReceiptHeader, WarehouseActivityHeader);
        LibraryWarehouse.RegisterWhseActivity(WarehouseActivityHeader);

        // [THEN] The quantity left the receipt bin and no warehouse quantity was added
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", 0);
        VerifyWarehouseQuantity(Item."No.", Location.Code, '', Quantity);
    end;

    [Test]
    procedure LastOperationWithLotReceiptAndPutAwayOnDirectedLocation()
    var
        Item: Record Item;
        ItemLedgerEntry: Record "Item Ledger Entry";
        Location: Record Location;
        PostedWhseReceiptHeader: Record "Posted Whse. Receipt Header";
        ProdOrderLine: Record "Prod. Order Line";
        ProductionOrder: Record "Production Order";
        PurchaseHeader: Record "Purchase Header";
        PurchaseLine: Record "Purchase Line";
        ReservationEntry: Record "Reservation Entry";
        WarehouseActivityHeader: Record "Warehouse Activity Header";
        WarehouseActivityLine: Record "Warehouse Activity Line";
        WarehouseReceiptHeader: Record "Warehouse Receipt Header";
        WorkCenter: array[2] of Record "Work Center";
        NoSeries: Codeunit "No. Series";
        LotNo: Code[50];
        Quantity: Decimal;
    begin
        // [SCENARIO] The lot assigned on the production order line follows the last operation through the warehouse receipt and the put-away on a directed location
        Initialize();
        Quantity := LibraryRandom.RandIntInRange(5, 10);

        // [GIVEN] A released production order for a lot-tracked item on a directed location and a subcontracting purchase order for the last operation
        CreateSubcontractingOrderOnDirectedLocation(Item, Location, ProductionOrder, PurchaseHeader, PurchaseLine, WorkCenter, 2, true, Quantity);

        // [GIVEN] A lot number on the production order line
        ProdOrderLine.SetRange(Status, ProductionOrder.Status);
        ProdOrderLine.SetRange("Prod. Order No.", ProductionOrder."No.");
        ProdOrderLine.FindFirst();
        LotNo := NoSeries.GetNextNo(Item."Lot Nos.");
        LibraryManufacturing.CreateProdOrderItemTracking(ReservationEntry, ProdOrderLine, '', LotNo, Quantity);

        // [WHEN] The warehouse receipt is created and posted
        SubcWarehouseLibrary.CreateWarehouseReceiptFromPurchaseOrder(PurchaseHeader, WarehouseReceiptHeader);
        SubcWarehouseLibrary.PostWarehouseReceipt(WarehouseReceiptHeader, PostedWhseReceiptHeader);

        // [THEN] The receipt bin holds the received quantity, all of it with the lot number
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", Quantity);
        VerifyWarehouseLotQuantity(Item."No.", Location.Code, LotNo, Quantity);
        VerifyNoWarehouseEntryWithoutLot(Item."No.", Location.Code);
        VerifyRoutingLineFinished(PurchaseLine, true);

        // [THEN] The put-away lines carry the lot number
        FindPutAway(PostedWhseReceiptHeader, WarehouseActivityHeader);
        WarehouseActivityLine.SetRange("Activity Type", WarehouseActivityHeader.Type);
        WarehouseActivityLine.SetRange("No.", WarehouseActivityHeader."No.");
        WarehouseActivityLine.SetFilter("Lot No.", '<>%1', LotNo);
        Assert.RecordIsEmpty(WarehouseActivityLine);

        // [WHEN] The put-away is registered
        LibraryWarehouse.RegisterWhseActivity(WarehouseActivityHeader);

        // [THEN] The lot left the receipt bin, the warehouse quantity of the lot is unchanged and the output carries the lot
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", 0);
        VerifyWarehouseLotQuantity(Item."No.", Location.Code, LotNo, Quantity);
        VerifyNoWarehouseEntryWithoutLot(Item."No.", Location.Code);
        ItemLedgerEntry.SetRange("Item No.", Item."No.");
        ItemLedgerEntry.SetRange("Location Code", Location.Code);
        ItemLedgerEntry.SetRange("Entry Type", ItemLedgerEntry."Entry Type"::Output);
        ItemLedgerEntry.SetRange("Lot No.", LotNo);
        ItemLedgerEntry.CalcSums(Quantity);
        Assert.AreEqual(Quantity, ItemLedgerEntry.Quantity, 'The output item ledger entries should carry the lot number');
    end;

    [Test]
    procedure PartialReceiptsOfLastOperationOnDirectedLocation()
    var
        Item: Record Item;
        Location: Record Location;
        PostedWhseReceiptHeader: Record "Posted Whse. Receipt Header";
        ProductionOrder: Record "Production Order";
        PurchaseHeader: Record "Purchase Header";
        PurchaseLine: Record "Purchase Line";
        WarehouseActivityHeader: Record "Warehouse Activity Header";
        WarehouseReceiptHeader: Record "Warehouse Receipt Header";
        WorkCenter: array[2] of Record "Work Center";
        PartialQuantity: Decimal;
        Quantity: Decimal;
    begin
        // [SCENARIO] Two partial warehouse receipts of the last operation on a directed location each get their own put-away and the operation is finished after the second
        Initialize();
        PartialQuantity := LibraryRandom.RandIntInRange(3, 6);
        Quantity := 2 * PartialQuantity;

        // [GIVEN] A released production order on a directed location and a subcontracting purchase order for the last operation
        CreateSubcontractingOrderOnDirectedLocation(Item, Location, ProductionOrder, PurchaseHeader, PurchaseLine, WorkCenter, 2, false, Quantity);
        SubcWarehouseLibrary.CreateWarehouseReceiptFromPurchaseOrder(PurchaseHeader, WarehouseReceiptHeader);

        // [WHEN] Half of the quantity is received and put away
        SubcWarehouseLibrary.PostPartialWarehouseReceipt(WarehouseReceiptHeader, PartialQuantity, PostedWhseReceiptHeader);
        FindPutAway(PostedWhseReceiptHeader, WarehouseActivityHeader);
        LibraryWarehouse.RegisterWhseActivity(WarehouseActivityHeader);

        // [THEN] Half of the output is posted and stored, and the operation is not finished
        SubcWarehouseLibrary.VerifyItemLedgerEntry(Item."No.", PartialQuantity, Location.Code);
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", 0);
        VerifyWarehouseQuantity(Item."No.", Location.Code, '', PartialQuantity);
        VerifyRoutingLineFinished(PurchaseLine, false);

        // [WHEN] The remaining quantity is received and put away
        SubcWarehouseLibrary.PostPartialWarehouseReceipt(WarehouseReceiptHeader, Quantity - PartialQuantity, PostedWhseReceiptHeader);
        FindPutAway(PostedWhseReceiptHeader, WarehouseActivityHeader);
        LibraryWarehouse.RegisterWhseActivity(WarehouseActivityHeader);

        // [THEN] The full output is posted and stored, and the operation is finished
        SubcWarehouseLibrary.VerifyItemLedgerEntry(Item."No.", Quantity, Location.Code);
        SubcWarehouseLibrary.VerifyCapacityLedgerEntry(WorkCenter[2]."No.", Quantity);
        VerifyWarehouseQuantity(Item."No.", Location.Code, Location."Receipt Bin Code", 0);
        VerifyWarehouseQuantity(Item."No.", Location.Code, '', Quantity);
        VerifyRoutingLineFinished(PurchaseLine, true);
    end;

    [Test]
    procedure NotLastOperationReceiptOnDirectedLocation()
    var
        CapacityLedgerEntry: Record "Capacity Ledger Entry";
        Item: Record Item;
        Location: Record Location;
        PostedWhseReceiptHeader: Record "Posted Whse. Receipt Header";
        ProductionOrder: Record "Production Order";
        PurchaseHeader: Record "Purchase Header";
        PurchaseLine: Record "Purchase Line";
        WarehouseActivityLine: Record "Warehouse Activity Line";
        WarehouseReceiptHeader: Record "Warehouse Receipt Header";
        WarehouseReceiptLine: Record "Warehouse Receipt Line";
        WorkCenter: array[2] of Record "Work Center";
        Quantity: Decimal;
    begin
        // [SCENARIO] An operation that is not the last one is received with a warehouse receipt on a directed location without any warehouse movement
        Initialize();
        Quantity := LibraryRandom.RandIntInRange(5, 10);

        // [GIVEN] A released production order on a directed location and a subcontracting purchase order for an operation that is not the last one
        CreateSubcontractingOrderOnDirectedLocation(Item, Location, ProductionOrder, PurchaseHeader, PurchaseLine, WorkCenter, 1, false, Quantity);

        // [WHEN] The warehouse receipt is created
        SubcWarehouseLibrary.CreateWarehouseReceiptFromPurchaseOrder(PurchaseHeader, WarehouseReceiptHeader);

        // [THEN] The warehouse receipt line is a not-last-operation line without a base quantity
        WarehouseReceiptLine.SetRange("No.", WarehouseReceiptHeader."No.");
        WarehouseReceiptLine.FindFirst();
        Assert.AreEqual("Subc. Purchase Line Type"::NotLastOperation, WarehouseReceiptLine."Subc. Purchase Line Type", 'The warehouse receipt line should be a not-last-operation line');
        Assert.AreEqual(0, WarehouseReceiptLine."Qty. (Base)", 'A not-last-operation warehouse receipt line should have no base quantity');

        // [WHEN] The warehouse receipt is posted
        SubcWarehouseLibrary.PostWarehouseReceipt(WarehouseReceiptHeader, PostedWhseReceiptHeader);

        // [THEN] The capacity is posted and the operation is finished
        CapacityLedgerEntry.SetRange("Order No.", ProductionOrder."No.");
        CapacityLedgerEntry.SetRange("Work Center No.", WorkCenter[1]."No.");
        CapacityLedgerEntry.FindFirst();
        Assert.AreEqual(Quantity, CapacityLedgerEntry."Output Quantity" / CapacityLedgerEntry."Qty. per Unit of Measure", 'The capacity ledger entry should have the received output quantity');
        VerifyRoutingLineFinished(PurchaseLine, true);

        // [THEN] No output, no warehouse entry and no put-away exist
        SubcWarehouseLibrary.VerifyNoItemLedgerEntry(Item."No.", Location.Code);
        SubcWarehouseLibrary.VerifyNoWarehouseEntry(Item."No.", Location.Code);
        WarehouseActivityLine.SetRange("Activity Type", WarehouseActivityLine."Activity Type"::"Put-away");
        WarehouseActivityLine.SetRange("Location Code", Location.Code);
        Assert.RecordIsEmpty(WarehouseActivityLine);
    end;

    local procedure CreateSubcontractingOrderOnDirectedLocation(var Item: Record Item; var Location: Record Location; var ProductionOrder: Record "Production Order"; var PurchaseHeader: Record "Purchase Header"; var PurchaseLine: Record "Purchase Line"; var WorkCenter: array[2] of Record "Work Center"; OperationIndex: Integer; LotTracked: Boolean; Quantity: Decimal)
    var
        MachineCenter: array[2] of Record "Machine Center";
        Vendor: Record Vendor;
        WarehouseEmployee: Record "Warehouse Employee";
    begin
        // The routing has two subcontracted operations: work center 1 is not the last operation, work center 2 is the last one
        SubcWarehouseLibrary.CreateAndCalculateNeededWorkAndMachineCenter(WorkCenter, MachineCenter, true);
        if LotTracked then
            SubcWarehouseLibrary.CreateLotTrackedItemForProductionWithSetup(Item, WorkCenter, MachineCenter)
        else
            SubcWarehouseLibrary.CreateItemForProductionIncludeRoutingAndProdBOM(Item, WorkCenter, MachineCenter);
        SubcWarehouseLibrary.UpdateProdBomAndRoutingWithRoutingLink(Item, WorkCenter[OperationIndex]."No.");

        LibraryWarehouse.CreateFullWMSLocation(Location, 3);
        LibraryWarehouse.CreateWarehouseEmployee(WarehouseEmployee, Location.Code, false);

        Vendor.Get(WorkCenter[OperationIndex]."Subcontractor No.");
        Vendor."Subc. Location Code" := Location.Code;
        Vendor."Location Code" := Location.Code;
        Vendor.Modify();

        SubcWarehouseLibrary.CreateAndRefreshProductionOrder(
            ProductionOrder, "Production Order Status"::Released,
            ProductionOrder."Source Type"::Item, Item."No.", Quantity, Location.Code);
        SubcWarehouseLibrary.UpdateSubMgmtSetupWithReqWkshTemplate();
        SubcWarehouseLibrary.CreateSubcontractingOrderFromProdOrderRouting(Item."Routing No.", WorkCenter[OperationIndex]."No.", PurchaseLine);
        PurchaseHeader.Get(PurchaseLine."Document Type", PurchaseLine."Document No.");
    end;

    local procedure FindPutAway(PostedWhseReceiptHeader: Record "Posted Whse. Receipt Header"; var WarehouseActivityHeader: Record "Warehouse Activity Header")
    begin
        Clear(WarehouseActivityHeader);
        SubcWarehouseLibrary.CreatePutAwayFromPostedWhseReceipt(PostedWhseReceiptHeader, WarehouseActivityHeader);
        Assert.AreEqual(WarehouseActivityHeader.Type::"Put-away", WarehouseActivityHeader.Type, 'A put-away should exist for the posted warehouse receipt');
    end;

    local procedure VerifyWarehouseReceiptLineBin(WarehouseReceiptHeader: Record "Warehouse Receipt Header"; ExpectedBinCode: Code[20])
    var
        WarehouseReceiptLine: Record "Warehouse Receipt Line";
    begin
        WarehouseReceiptLine.SetRange("No.", WarehouseReceiptHeader."No.");
        WarehouseReceiptLine.FindFirst();
        Assert.AreEqual(ExpectedBinCode, WarehouseReceiptLine."Bin Code", 'The warehouse receipt line should use the receipt bin of the location');
    end;

    local procedure VerifyWarehouseQuantity(ItemNo: Code[20]; LocationCode: Code[10]; BinCode: Code[20]; ExpectedQuantityBase: Decimal)
    var
        WarehouseEntry: Record "Warehouse Entry";
    begin
        // A blank bin code verifies the total warehouse quantity of the item at the location
        WarehouseEntry.SetRange("Item No.", ItemNo);
        WarehouseEntry.SetRange("Location Code", LocationCode);
        if BinCode <> '' then
            WarehouseEntry.SetRange("Bin Code", BinCode);
        WarehouseEntry.CalcSums("Qty. (Base)");
        Assert.AreEqual(ExpectedQuantityBase, WarehouseEntry."Qty. (Base)", 'Warehouse entry quantity mismatch');
    end;

    local procedure VerifyWarehouseLotQuantity(ItemNo: Code[20]; LocationCode: Code[10]; LotNo: Code[50]; ExpectedQuantityBase: Decimal)
    var
        WarehouseEntry: Record "Warehouse Entry";
    begin
        WarehouseEntry.SetRange("Item No.", ItemNo);
        WarehouseEntry.SetRange("Location Code", LocationCode);
        WarehouseEntry.SetRange("Lot No.", LotNo);
        WarehouseEntry.CalcSums("Qty. (Base)");
        Assert.AreEqual(ExpectedQuantityBase, WarehouseEntry."Qty. (Base)", 'Warehouse entry quantity of the lot mismatch');
    end;

    local procedure VerifyNoWarehouseEntryWithoutLot(ItemNo: Code[20]; LocationCode: Code[10])
    var
        WarehouseEntry: Record "Warehouse Entry";
    begin
        WarehouseEntry.SetRange("Item No.", ItemNo);
        WarehouseEntry.SetRange("Location Code", LocationCode);
        WarehouseEntry.SetRange("Lot No.", '');
        Assert.RecordIsEmpty(WarehouseEntry);
    end;

    local procedure VerifyRoutingLineFinished(PurchaseLine: Record "Purchase Line"; ExpectedFinished: Boolean)
    var
        ProdOrderRoutingLine: Record "Prod. Order Routing Line";
    begin
        ProdOrderRoutingLine.Get(
            "Production Order Status"::Released, PurchaseLine."Prod. Order No.", PurchaseLine."Routing Reference No.",
            PurchaseLine."Routing No.", PurchaseLine."Operation No.");
        Assert.AreEqual(
            ExpectedFinished, ProdOrderRoutingLine."Routing Status" = ProdOrderRoutingLine."Routing Status"::Finished,
            'Unexpected routing status of the subcontracted operation');
    end;
}
