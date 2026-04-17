trigger ContactSanctionTrigger on Contact (before insert, before update) {
    ContactSanctionHandler.handleBeforeUpsert(Trigger.new);
}